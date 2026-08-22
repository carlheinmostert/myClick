import SwiftUI
import Combine

// MARK: - LightTablePublishModel — the §13 Publish model, bound to the REAL Light Table
//
// This is the production counterpart of `PublishViewModel` (StreamingUI/Publish), but it operates on the
// REAL Light Table's `LightTableFrame`s instead of the StreamingUI demo `StreamCapture`s, and its My Photos
// band routes through the SAME leak-boundary `develop`/`saver` gate the table already guards (writing to
// Apple Photos is the irreversible step — feedback_develop_is_the_leak_boundary). It encodes the §13 rules
// AS REVISED BY THE STREAMING-PUBLISH WAVE:
//
//   - Bands are ALL current non-family Clicks with streaming enabled that this account can also CAPTURE in
//     (`streamingClickIDs` from `list_my_clicks()`, refreshed on every roster pass) + a synthetic My Photos
//     band — NOT limited to this photo's `LightTableFrame.contributingClickIDs` (the ADR-0014 provenance set
//     still drives recognition; publish destinations follow the membership streaming flag + `can_capture`).
//     The `can_capture` half is C29: without it the rack listed destinations the server refuses on every
//     flick. The server (`authorize_stream_upload` / `publish_stream_blob`) is still the authorisation —
//     giving up `can_capture` is cryptographically inert, so only the RPC can actually stop a publish.
//   - ARMING IS STICKY ACROSS PHOTOS (INV-1). A freshly-centred photo arms NOTHING by itself; humans
//     publish in BATCHES, so an armed Click ("Class 3B") stays armed as the user pages to the next photo.
//     The armed set is keyed by Click IDENTITY, never reset per frame. Disarming is sticky too: once a band
//     is turned off it stays off until the user manually re-arms it. `setCurrentFrame` ONLY tracks which
//     frame is centred (for coverage display + flick validity) — it NEVER re-derives `armed`.
//   - Every streaming-on destination Click (from `list_my_clicks()`, not provenance-limited) is a valid
//     publish band; coverage counts recognised faces against THAT Click's roster regardless of whether the
//     photo's provenance set includes it. My Photos is always valid.
//   - RED / GREEN states (INV-2, functional colour, approved): a RED band label = armed but this photo has
//     ZERO recognised faces for that Click — ADVISORY ONLY, it STILL PUBLISHES (a scenery shot with no kids
//     must still stream). A GREEN band label = a CANDIDATE: not armed, but this photo HAS faces for it.
//     Band order: Live/armed destinations first (including My Photos), then non-live Clicks by matching-face
//     coverage for the centred photo, then non-live My Photos. There is no separate manual pin state.
//   - A downward flick dispatches to the CURRENT sticky armed set (intersected with this photo's valid
//     targets). It does NOT recompute arming at flick time. A flick with nothing armed-and-valid FAILS LOUD
//     (the view bounces, fires one rejection haptic, shows "Pick a stream to publish to") — never a silent
//     no-op (CLAUDE.md "no silent fallbacks", fail-closed).
//   - Publishing is an UPLOAD: the flowing glyph's horizontal position = REAL upload progress, with a
//     progress ring filling clockwise with the SAME value, fully closed as the glyph reaches the right edge.
//     DEPARTURE = SERVER ACK (the relay returns `PublishedBlob`), not ring-100% — the glyph holds at the
//     edge for the final beat then leaves only on confirmed receipt. FAIL LOUD: an upload error freezes the
//     glyph where the bytes stopped (ring frozen) + an explicit caption + rejection haptic — it NEVER slides
//     off (that would falsely read as delivered). Catching a still-drifting glyph CANCELS the in-flight
//     upload (it is mid-upload, not yet on the server). Once it has exited (on server), recall is the durable
//     Outbound-side Retract.
//   - My Photos is DISTINCT from Publish: the rename of the old "Develop"-to-Photos action; there is no
//     "develop" verb any more (§13.4).
//
// COVERAGE (§13.2): coverage(C) = the count of this photo's recognised subjects who are sharing-ON
// (OptIn.distribute == true) in Click C — the faces that would actually stay CLEAR in C's published copy.
// The per-Click distribute map is read async (`distributeByClick`) and CACHED (`distributeCache`), refreshed
// off `setCurrentFrame`; `coverage(of:in:)` is sync (it runs in hot render paths) and reads ONLY the cache,
// FAIL-CLOSED — a subject with no real person id, or absent from the cache, or whose flag is not an explicit
// `true`, is NOT counted. The SAME read backs the seal path, so this chip count and the published pixels
// agree (the green/red/grey band colour reflects who actually stays clear).

@MainActor
final class LightTablePublishModel: ObservableObject {

    // MARK: Injected world

    private let relay: StreamRelayApiClient
    /// Resolves an opaque Click id to its on-device display name (the relay never sees the name). The host
    /// passes the same `contributingClicks` name source the viewfinder chip + provenance report use.
    private let clickName: (UUID) -> String
    /// #480 (corrected, build 892): LIVE "is this the FAMILY Click?" — true for the `category == .family`
    /// Click only. `validBands` drops ONLY the family Click from the Publish destinations (the SAME signal
    /// the Clicks list uses to hide My Family); a peer/school Click ALWAYS shows, even single-member. My
    /// Photos still stands. Resolved by id at render time (the host reads the camera model's live
    /// `familyClickIDs`), so it stays correct without a relaunch.
    private let isFamilyClick: (UUID) -> Bool
    /// The account's PUBLISH DESTINATIONS: active, non-family, `streaming_enabled == true` Clicks it also
    /// holds `can_capture` in, from `list_my_clicks()`, in server list order (C29 — the roster provider owns
    /// the predicate). Destination bands are drawn from this list — not from `frame.contributingClickIDs`.
    /// Live-updated when the hub toggles streaming, the photographer right changes, or `refreshRoster()`
    /// lands (build 1137 fix — was frozen at configure).
    @Published private(set) var streamingClickIDs: [UUID]
    /// The My Photos save — the leak boundary. The host wires this to `session.saveToMyPhotos(_:using:)` — the
    /// per-frame leak-boundary save — so the My Photos band inherits the table's irreversible-write gate; the
    /// model never writes to Apple Photos directly. Returns true on a successful save.
    private let saveToMyPhotos: (UUID) async -> Bool
    /// Build 901: the host's per-frame publish OUTCOME sink — `(frameID, success)`. Fired ONCE per flicked
    /// frame, only after EVERY armed destination for that frame has resolved: `success == true` iff ALL armed
    /// destinations were really delivered (each Click stream server-ack'd AND the My Photos save returned
    /// true). The host CONSUMES the frame (removes it from the table) on success, and RESTORES it (un-hides the
    /// negative) on failure. HARD INVARIANT: never removed unless delivered to ALL armed destinations — a
    /// cancel/catch or any fail-loud counts as not-delivered, so the photo stays/returns. No-op default.
    private let onPublishOutcome: (_ frameID: UUID, _ success: Bool) -> Void
    /// Build 908: fired EXACTLY when the publish DRAIN finishes (teleport p == 1, the in-place dissolve has
    /// drained away), once per teleport, with the drained frame's id. The host ties the STRIP HEAL to this moment
    /// — the flicked frame stays IN `negativeFrames` (slot held, cover-flow unchanged + centred) for the whole
    /// drain, and only HERE does the host remove it via the PROVEN `disablesAnimations` swap (the centering-safe
    /// delta from build 906, which used a bare `requestShred` and collapsed the strip). Separate from
    /// `onPublishOutcome`, which gates the irreversible crypto-shred on confirmed delivery. No-op default.
    private let onTeleportEnd: (_ frameID: UUID) -> Void

    /// AN15 / UI2S-2 (2026-07-23): fired when a RETRY begins, so the host can RE-ARM its publish handshake
    /// (`consumingFrameIDs`) for this frame. The retry path resolves "consumed" via a glyph-phase scan
    /// (`maybeCompleteFrameAfterRetry`) that is decoupled from the flick path's `consumingFrameIDs` handshake —
    /// and that handshake's id was evicted by the failure branch of `applyPublishOutcome` (it removes
    /// unconditionally). Without a re-arm, the retry's success outcome hits the host guard
    /// (`consumingFrameIDs.contains`) and is dropped before reaching `confirmShred`, so the sealed original is
    /// never shredded and the frame never leaves the Light Table. Re-arming at retry start restores the
    /// handshake so the success reaches the crypto-shred. No-op default (tests / hosts without the handshake).
    private let onRetryArmed: (_ frameID: UUID) -> Void
    /// First-publish blast-radius copy: id -> subscriber count, for the one-time confirm. Empty until the
    /// real subscriber count lands; absent ids fall back to a generic "Published →" note.
    private let blastRadius: [UUID: Int]
    /// The ASYNC per-Click read of per-CHILD distribution consent (keyed by SERVER person id → `distribute`).
    /// `coverage(of:in:)` is SYNC and runs in hot render paths, but this read is async, so the model CACHES
    /// the result per Click (`distributeCache`) and refreshes it off `setCurrentFrame`; `coverage()` only ever
    /// reads the cache. Returns `nil` when the read FAILED — distinct from a successful read that is genuinely
    /// EMPTY ("nobody consented" is valid data). A FAILED read NEVER overwrites a previously-cached map (the
    /// Click is marked stale instead), so a transient error can't re-blur a true member mid-session; only a
    /// SUCCESSFUL read (including a successful empty one) may replace a Click's map. FAIL-CLOSED: a Click
    /// absent from the cache (no successful read has EVER landed) counts ZERO coverage, so a never-read Click
    /// can only ever UNDER-count (never over-count a sharing-off child as clear). The seal path shares the
    /// same underlying server read (wrapped error→empty there — over-blur at seal, never a leak).
    private let distributeByClick: (UUID) async -> [UUID: Bool]?

    /// K28: durable persistence for the sticky armed INTENT. Restored into `armedIntent` at init (so the armed
    /// state is already live the instant the rebuilt model mounts) and written on every arm/disarm change.
    private let armedStore: ArmedClicksStore

    /// Build 901: per-flicked-frame delivery tally — how many armed destinations are still outstanding, and
    /// whether any has already failed/cancelled. When `remaining` hits 0 the aggregate outcome fires
    /// `onPublishOutcome` exactly once. Keyed by frame id (a multi-arm flick shares one tally).
    private struct DeliveryTally { var remaining: Int; var anyFailed: Bool }
    private var deliveryTallies: [UUID: DeliveryTally] = [:]

    // MARK: Published state

    /// The current frame the rack is centred on. Set by the host as the loupe/strip pages. Used ONLY for
    /// coverage display + flick validity — NEVER to re-derive `armedClicks` (the sticky-arming guard).
    @Published private(set) var currentFrameID: UUID?

    /// The STICKY armed INTENT — the durable set of Click ids (or the My Photos pseudo-id) the user has
    /// switched on. Keyed by identity, inherited across paging (INV-1) AND persisted across surface navigation
    /// and app kill (K28: `armedStore`). A Click stays here until the user manually disarms it; disarm is
    /// sticky too. This is NEVER pruned by a transient gate (e.g. K14 offline gating emptying the active
    /// streaming targets) — the intent survives so it re-applies the moment the destinations return. The
    /// EFFECTIVE armed set (intent intersected with the currently-valid destinations) is `armedClicks`.
    @Published private(set) var armedIntent: Set<UUID> = []

    /// The destination currently being VIEWED through its lens — the table shows THIS destination's exact
    /// outgoing render (spec section 7.2). nil = your copy (the local render). RADIO: at most one at a time.
    /// Viewing is INDEPENDENT of arming (`armedClicks`): peek without arming, arm without peeking. Not
    /// persisted (a lens is a transient inspection, unlike the sticky armed intent).
    @Published private(set) var viewingDestinationID: UUID?

    /// The EFFECTIVE armed set: the durable `armedIntent` narrowed to destinations that are valid RIGHT NOW —
    /// My Photos (always valid) plus every currently streaming-on, non-family destination Click. Everything
    /// that reads "is this armed / what will the flick publish to" reads THIS, so a stale id (a Click the user
    /// has since left) or a gate that has emptied the streaming targets never arms a real destination, while
    /// the durable intent behind it is untouched.
    var armedClicks: Set<UUID> {
        let live = Set(streamingClickIDs.filter { !isFamilyClick($0) })
        return armedIntent.filter { $0 == myPhotosID || live.contains($0) }
    }

    /// The flowing-river glyphs per band id (a freshly published copy drifting downstream as it uploads).
    @Published private(set) var flowing: [UUID: [LightTableFlowingGlyph]] = [:]

    /// A transient fail-loud / confirmation caption (the view shows it as a banner, then it auto-clears).
    @Published var status: String?

    /// A80 (repair) — the publish-time SOUND honesty line, in a slot of its own.
    ///
    /// It used to share `status`, and `flash` is cancel-and-replace: the delivery confirmation of the very same
    /// publish overwrote it, on a fixed 2.25-second timer for My Photos (inside the 2.4-second dwell, every
    /// time) and on the server's ack with no floor at all for a Click. So the line most likely to be cut short
    /// was the one about other people's voices leaving the phone. Two different statements about the same
    /// moment need two slots; there is nothing to arbitrate.
    @Published var soundNotice: String?

    /// How long the sound line stays up. Longer than `flash`'s 2.4 seconds on purpose: it is a longer sentence
    /// and the only one on this surface a reader cannot afford to half-read.
    static let soundNoticeDwell: TimeInterval = 6

    /// The failure sheet currently presented for a frozen publish glyph (tap the red badge to open). nil at rest.
    @Published var presentedFailure: LightTablePublishFailureDetail?

    /// The honest video-length gate, presented BEFORE publishing when a clip is longer than the §11.2.1
    /// distribution cap (spec: "Publish gate"). Reassuring, not a scold — never the old fake-Retry. nil at rest.
    @Published var presentedVideoCapGate: VideoCapGate?

    /// A one-shot bump on a rejected flick (nothing armed-and-valid), so the view can pulse the bands once.
    @Published private(set) var rejectionPulse: Int = 0

    /// Build 898: the ACTIVE teleport drive (nil when no publish is teleporting in). The rack's teleport
    /// overlay reads its `p` (lock-sync drain/rebuild) + `frameID` + `targetBandIDs`. One at a time: a new
    /// armed flick replaces it (its own glyphs are freshly spawned `teleporting`).
    @Published private(set) var teleport: LightTableTeleport?

    /// The destination-lens render engine (build 1512 staleness fix): generation-correct application of the
    /// async per-(photo, destination) lens renders, off-main resolve, bounded per-key cache. Owned here so
    /// the cache survives paging (the model outlives the per-plate `LensedCentrePicture` instances); the
    /// view observes it directly. Its fail-loud caption is wired to `flash` in `init`.
    let lensEngine = DestinationLensEngine()

    /// The CACHED per-Click distribute map (`clickID → [personID: distribute]`), refreshed off
    /// `setCurrentFrame` from the async `distributeByClick` read. `coverage()` reads ONLY this cache (it is
    /// sync + on the hot path). NOT-LOADED vs LOADED-EMPTY are distinct: a Click ABSENT from this map has
    /// never had a successful read land (not loaded — fail-closed, zero coverage); a Click PRESENT with an
    /// empty inner map was successfully read as "nobody consented" (valid data, also zero coverage). A FAILED
    /// refresh NEVER writes here — the last-known-good map is kept (see `distributeStaleClicks`), so a
    /// transient read error can't clobber a good map and re-blur a true member. FAIL-CLOSED: a Click absent
    /// here, or a person absent from a Click's inner map, or a person whose flag is not an explicit `true`,
    /// is NOT counted as clear coverage — so an unread Click can only under-count, never present a
    /// sharing-off child as clear. Published so the bands re-render the moment a read lands.
    @Published private(set) var distributeCache: [UUID: [UUID: Bool]] = [:]
    /// Clicks whose MOST RECENT distribute read FAILED. A failed re-read keeps the last-known-good map in
    /// `distributeCache` (never clobbers it with an error artefact) and lands the Click here instead; the
    /// next SUCCESSFUL read clears it. A Click here with a cached map serves last-known-good (stale) data;
    /// one here with NO cached map has never loaded (fail-closed, zero coverage). Diagnostic surfaces
    /// (`distributeDiagnosticSource`, the dev overlay) show "+stale"; decisions read the cache as usual.
    @Published private(set) var distributeStaleClicks: Set<UUID> = []

    /// The per-Click distribute LOAD STATE — the not-loaded vs loaded-empty vs stale disambiguation the
    /// `distributeCache[click] ?? [:]` read sites can't express on their own. Consumers that need to tell
    /// "no data ever" (obscure-by-default until a successful load) from "loaded, nobody consented" (valid
    /// data) from "kept last-known-good after a failed refresh" read this.
    enum DistributeLoadState: Equatable {
        /// No successful read has EVER landed for this Click. Fail-closed: zero coverage, every subject
        /// unconfirmed → obscured, until a successful load.
        case notLoaded
        /// A successful read landed and is current (the most recent refresh succeeded). The map may be
        /// genuinely empty — that is valid "nobody consented" data.
        case loaded([UUID: Bool])
        /// The most recent refresh FAILED; this is the kept last-known-good map (never clobbered by the
        /// error). Decisions still read it — over-blur-safe, and strictly better than an empty artefact.
        case stale([UUID: Bool])
    }

    func distributeLoadState(for click: UUID) -> DistributeLoadState {
        guard let map = distributeCache[click] else { return .notLoaded }
        return distributeStaleClicks.contains(click) ? .stale(map) : .loaded(map)
    }

    /// OFFLINE LAUNCH HYDRATION (offline hardening, 2026-07-08): seed the distribute cache from the
    /// persisted hub snapshot's within-tolerance consent maps, so a cold OFFLINE launch resolves lens
    /// verdicts, chip coverage counts, and seals exactly like a session whose live reads already landed.
    /// STRICTLY WEAKER THAN A LIVE READ: a Click already present in the cache (a live read landed first)
    /// is NEVER overwritten — the seed only fills absent Clicks. Seeded entries land as LOADED (not
    /// stale): the snapshot copy is the last SUCCESSFUL read, within the same 24h freshness bar as an
    /// in-session cache, and the caller (`DistributeConsentSnapshot.usableMaps`) has already excluded
    /// anything beyond tolerance — an expired Click simply stays absent (not-loaded, fail-closed) and
    /// the hub's existing staleness surface tells the user why. A later FAILED live refresh keeps a
    /// seeded map exactly like any other last-known-good (57be119e).
    func seedDistributeCache(_ maps: [UUID: [UUID: Bool]]) {
        for (clickID, map) in maps where distributeCache[clickID] == nil {
            distributeCache[clickID] = map
        }
    }

    /// The in-flight distribute refresh, cancelled + replaced when the centred frame changes so a stale read
    /// never clobbers a newer one.
    private var distributeRefreshTask: Task<Void, Never>?
    /// DIAGNOSTIC ONLY (build-1513 lens-verdict nondeterminism): how many distribute refresh sweeps are
    /// currently running — feeds the decision ledger's `distSource` label ("+refreshing") so a resolve
    /// logged against a cold/stale map is distinguishable from one logged against a settled read. Never
    /// read by any decision.
    private(set) var distributeRefreshesInFlight = 0

    /// DIAGNOSTIC ONLY: where the distribute map handed to a lens resolve came from — "absent" (no
    /// SUCCESSFUL read has ever landed for this Click: not loaded, cancelled mid-sweep, or the Click was
    /// never refreshed) vs "cached(n)" (a successful read landed; n entries — a genuinely-empty successful
    /// read is cached(0), and a FAILED re-read no longer masquerades as one: it keeps the last-known-good
    /// map and adds "+stale"), plus "+refreshing" while a sweep is in flight. Feeds the decision ledger +
    /// dev overlay; never a decision input.
    func distributeDiagnosticSource(for click: UUID) -> String {
        var base = distributeCache[click].map { "cached(\($0.count))" } ?? "absent"
        if distributeStaleClicks.contains(click) { base += "+stale" }
        return distributeRefreshesInFlight > 0 ? base + "+refreshing" : base
    }

    // MARK: Constants

    /// The My Photos pseudo-band id (not a Click; the one band that saves to Apple Photos — the leak boundary).
    static let myPhotosID = UUID(uuidString: "00000000-0000-0000-0000-00000000FA00")!
    var myPhotosID: UUID { Self.myPhotosID }

    /// Global PUBLISH-timing scale (1 = real speed). The ONE factor that scales the whole publish/teleport
    /// animation: every PUBLISH timing — teleportDuration / myPhotosSimDuration / departureBeat ×this, and the
    /// channel-rain + chase-comet speeds ÷this (read in PublishBandRack + LightTableView as
    /// `LightTablePublishModel.publishSlowmo`). The real byte-driven upload progress can't be slowed (it's
    /// bytes-on-the-wire) — that's fine. Set >1 for a temporary screenshot slow-mo (build 903/908 used 10);
    /// restored to 1 in build 905/909 — real-speed timing (teleport ~0.5s entry, then Apple Photos in-lane
    /// 1s prep / 3s travel / 1s ack, rain/chase normal). LEAVE AT 1.
    static let publishSlowmo: Double = 1 // real speed (slow-mo was a temporary screenshot aid)

    /// The minimum on-band life of a delivered glyph after server ack, so a fast upload still reads as a
    /// flow rather than a flicker. The glyph holds at the right edge (ring full) for this final beat then
    /// departs. Tunable on device.
    /// K34 (Carl, 2026-07-06): 0.45s -> 0.225s — halved as part of the broader publish-gesture animation cut
    /// (the shared Click-stream departure beat, distinct from the My-Photos-specific `myPhotos*Duration`
    /// beats which K23 already halved and this change does NOT touch again).
    private let departureBeat: TimeInterval = 0.225 * LightTablePublishModel.publishSlowmo

    /// The progress at/above which all bytes are considered sent, so the glyph flips from the determinate
    /// FILL to the indeterminate CHASE (awaiting the server ack). Not exactly 1.0 so a callback that lands a
    /// hair short of 1 still trips the chase rather than stalling at a full-but-static border.
    private let chaseThreshold: Double = 0.999

    /// My Photos is a LOCAL Apple Photos save — no network, no real byte progress — so its travelling glyph
    /// is paced by a SIMULATED ramp of this duration (seconds) purely for visual consistency with a stream
    /// upload. CRITICAL: this paces the ANIMATION ONLY; it never simulates the OUTCOME. The real save runs in
    /// parallel and the glyph departs only on its confirmed success (or freezes + errors on failure). Tunable.
    /// Build 901: 5s → 4s — the Apple Photos "streaming" stage felt too long next to the snappier 1s prep.
    /// Build 911: 4s → 3s — the TRAVEL (middle) beat of the Apple Photos lane's precise IN-LANE 3-beat shape.
    /// K23 (Carl, 2026-07-06): 3s → 1.5s — halved again, the whole My Photos run still read as too slow.
    /// That shape runs AFTER the ~1s teleport entry (which is the SEPARATE drain/reconstitution, unchanged):
    /// teleport(~1s) → 0.5s PREP (`myPhotosPrepDuration`, a chase beat) → 1.5s TRAVEL (this fill) → 0.5s ACK
    /// (`myPhotosAckDuration`, a chase/hold) → depart. APPLE-PHOTOS ONLY; the Click STREAM lanes keep their
    /// REAL byte-driven timing (untouched). (Build 903: ×`publishSlowmo` for slow-mo — base value is now 1.5.)
    private let myPhotosSimDuration: TimeInterval = 1.5 * LightTablePublishModel.publishSlowmo

    /// Build 911: the Apple Photos lane's PREP beat (seconds) — a distinct "preparing" hold that runs IN-LANE
    /// AFTER the teleport reconstitution and BEFORE the determinate fill begins. Mirrors the stream lanes'
    /// `.sealing` phase: the glyph chases the comet (indeterminate) for this beat so the fill doesn't start the
    /// instant the teleport lands. APPLE-PHOTOS ONLY (streams seal for real, off-main). The opening beat of the
    /// in-lane 0.5s PREP + 1.5s TRAVEL + 0.5s ACK shape (K23: halved from 1s/3s/1s). (×`publishSlowmo` so
    /// slow-mo scales it — base value is now 0.5.)
    private let myPhotosPrepDuration: TimeInterval = 0.5 * LightTablePublishModel.publishSlowmo

    /// Build 911: the Apple Photos lane's ACK beat (seconds) — a confirmation/hold AFTER the fill completes and
    /// BEFORE departure, the closing beat of the in-lane 0.5s PREP + 1.5s TRAVEL + 0.5s ACK shape (K23: halved
    /// from 1s/3s/1s). Mirrors the streams' `.chasing` (awaiting-ack) phase: full border + lapping comet.
    /// APPLE-PHOTOS ONLY: the Click STREAM lanes keep their shorter shared `departureBeat` (real-ack flow). The
    /// depart still GATES on the REAL `saveToMyPhotos` outcome — on a save FAILURE the glyph freezes + error
    /// badge (fail-loud), no ack/depart. (×`publishSlowmo` like the others, so a future slow-mo scales it too —
    /// base value is now 0.5.)
    private let myPhotosAckDuration: TimeInterval = 0.5 * LightTablePublishModel.publishSlowmo

    /// Build 898: the publish TELEPORT ENTRY duration (seconds) — the SHARED drain + converging channel +
    /// bottom-up reconstitution for ALL lanes, run off one `p:0→1` over this window, after which the glyph hands
    /// off to the live phase machine at the lane middle. This is the ENTRY animation ONLY; the Apple Photos
    /// in-lane 0.5s prep + 1.5s travel + 0.5s ack (build 911; K23) runs AFTER this and is independent of it. Build 901:
    /// 1.3s → 1.0s. Build 911: 1.0s → 0.5s (halve the teleport — snappier drain/reconstitute everywhere; Carl).
    /// (The relay/seal Task runs in parallel, so by the time this ends the seal may be done + bytes flowing.)
    /// (Build 903: ×`publishSlowmo` for the temporary screenshot slow-mo — base value is now 0.25 (after K34).
    /// This flows into `teleport.duration`, so it slows BOTH the drain AND the bottom-up reconstitution `p`.)
    /// K34 (Carl, 2026-07-06): 0.5s -> 0.25s — halved again as part of the broader publish-gesture animation
    /// cut (this is the SHARED entry for every lane, Click stream and My Photos alike — not a My-Photos-only
    /// duration, so it is in scope here even though it also shortens the My Photos entry).
    private let teleportDuration: TimeInterval = 0.25 * LightTablePublishModel.publishSlowmo

    /// Clicks already shown their one-time first-publish blast-radius confirm this session.
    private var confirmedClicks: Set<UUID> = []

    private var flashTask: Task<Void, Never>?

    /// A80 (repair) — the sound line's own dwell task. Separate from `flashTask` so a delivery confirmation
    /// cannot cancel the sound line's countdown along with its own.
    private var soundNoticeTask: Task<Void, Never>?

    /// Build 898: the running teleport drive (the `p:0→1` ticker). Cancelled + replaced when a new armed flick
    /// teleports in, so two flicks never fight over `teleport`.
    private var teleportTask: Task<Void, Never>?

    /// Unified streams panel — up to three reusable visual lanes (round-robin 1→2→3→1). Each band with an
    /// in-flight glyph maps to a lane index; lanes collapse when every glyph in them has departed.
    static let visualLaneCount = 3
    @Published private(set) var activeVisualLanes: Set<Int> = []
    private var bandVisualLane: [UUID: Int] = [:]
    private var roundRobinLane: Int = 0

    init(relay: StreamRelayApiClient,
         clickName: @escaping (UUID) -> String,
         isFamilyClick: @escaping (UUID) -> Bool = { _ in false },
         streamingClickIDs: [UUID] = [],
         saveToMyPhotos: @escaping (UUID) async -> Bool,
         onPublishOutcome: @escaping (_ frameID: UUID, _ success: Bool) -> Void = { _, _ in },
         onTeleportEnd: @escaping (_ frameID: UUID) -> Void = { _ in },
         onRetryArmed: @escaping (_ frameID: UUID) -> Void = { _ in },
         blastRadius: [UUID: Int] = [:],
         distributeByClick: @escaping (UUID) async -> [UUID: Bool]? = { _ in [:] },
         armedStore: ArmedClicksStore = ArmedClicksStore()) {
        self.relay = relay
        self.clickName = clickName
        self.isFamilyClick = isFamilyClick
        self.streamingClickIDs = streamingClickIDs
        self.saveToMyPhotos = saveToMyPhotos
        self.onPublishOutcome = onPublishOutcome
        self.onTeleportEnd = onTeleportEnd
        self.onRetryArmed = onRetryArmed
        self.blastRadius = blastRadius
        self.distributeByClick = distributeByClick
        self.armedStore = armedStore
        // K28: restore the durable armed INTENT so the armed state is already active when this (freshly rebuilt
        // on every surface (re)mount, or on a cold app launch) model appears. NOT pruned here to the live
        // destinations — the durable intent is kept whole; `armedClicks` derives the effective set against the
        // current streaming memberships at read time, so a stale id is dropped from the effective set without
        // ever being erased from the durable intent.
        self.armedIntent = armedStore.load()
        // The lens engine's fail-loud sink: an obscurer failure for the PRESENTED selection flashes the same
        // loud caption the old inline resolve used (never a silently under-blurred lens).
        lensEngine.onFailure = { [weak self] message in self?.flash(message) }
    }

    /// A80 — does THIS frame's clip carry an audio track? `false` for a muted clip, `nil` for a still and for a
    /// clip whose probe has not resolved. Set by the host, which owns the playback surfaces that already know
    /// the answer for the centred clip and the session probe that answers for the rest. Defaults to `nil` so a
    /// harness / preview model simply never speaks (see `PublishSoundNotice.message` — only a POSITIVE answer
    /// does).
    var clipHasAudio: (LightTableFrame) -> Bool? = { _ in nil }

    /// A9x — is this frame mid-development? Host-supplied so the model stays free of the session. The `false`
    /// default leaves the sim rigs and unit harnesses exactly as they were.
    ///
    /// THE LEAK BOUNDARY at the model layer. The view gate stops the gesture; this stops the retry sheet,
    /// which the gesture never touches.
    var isDeveloping: (LightTableFrame) -> Bool = { _ in false }

    /// A80 — say, at the moment of publishing, that this clip's sound is going with it.
    ///
    /// Fired from EVERY publish start, so the honest gate's "publish the first N seconds" AND a retry of a
    /// failed publish carry it as well as the flick — all three send the same bytes with the same audio, and a
    /// fact that is only true on one route is not a fact. Per clip, per publish — never once per lifetime (see
    /// `PublishSoundNotice`).
    ///
    /// IT DOES NOT USE `flash`, AND THAT IS THE REPAIR. `flash` owns a single 2.4-second slot that every later
    /// message CANCELS AND REPLACES — and the messages that arrive next are the delivery confirmations of this
    /// very publish. "Saved to My Photos" lands on a fixed 2.25-second timer, so it cut this line short on every
    /// single My Photos publish; a stream confirmation lands on the server's ack with no floor at all, so on a
    /// fast link it could cut it to almost nothing. The sentence most likely to be truncated was the one
    /// standing between a parent and voices they did not think they were sending.
    private func announceSoundIfCarried(_ frame: LightTableFrame) {
        guard let message = PublishSoundNotice.message(hasAudio: clipHasAudio(frame),
                                                       isVideo: frame.isVideo) else { return }
        raiseSoundNotice(message)
    }

    /// A80 (repair) — the sound line's OWN dwell, in its own slot. Cancel-and-replace like `flash`, so a second
    /// publish re-states it rather than queueing behind the first, but nothing else on the surface can take the
    /// slot away from it.
    private func raiseSoundNotice(_ text: String) {
        soundNotice = text
        soundNoticeTask?.cancel()
        soundNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.soundNoticeDwell * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.soundNotice = nil }
        }
    }

    // MARK: Current photo + valid bands (ordered: Live, then coverage, then non-live My Photos)

    /// The valid destination streams for `frame`, ORDERED over ALL streaming-on destination Clicks
    /// (not provenance-limited): Live/armed destinations first, then every non-live stream sorted by coverage
    /// descending for the centred photo. My Photos remains available after the Click rows when not Live, but
    /// promotes with the same Live signal as a Click once armed.
    /// There is deliberately no separate manual pin state: Live is the sole promotion signal.
    func validBands(for frame: LightTableFrame?) -> [LightTablePublishBand] {
        // Only PUBLISHABLE destinations appear — the roster snapshot already filters `streaming_enabled` AND
        // `can_capture` (C29). A non-streaming Click, and a Click this account has no photographer right in,
        // are hidden entirely (not shown disabled): both would be refused by the server on every flick, and a
        // band you can arm but never publish through is worse than no band. An empty light table (nil frame)
        // still lists every such Click + My Photos — never Apple Photos alone.
        let destinations = streamingClickIDs.filter { !isFamilyClick($0) }
        func band(_ id: UUID) -> LightTablePublishBand {
            LightTablePublishBand(id: id, name: clickName(id), isMyPhotos: false,
                                  armed: armedClicks.contains(id),
                                  hasFaces: frame.map { coverage(of: $0, in: id) > 0 } ?? false,
                                  streamingEnabled: true)
        }
        let clickBands = destinations.map(band)
        let photosBand = myPhotosBand
        let live = (photosBand.armed ? [photosBand] : []) + clickBands.filter { $0.armed }
        let nonLive = clickBands.filter { !$0.armed }
        let sortedNonLive: [LightTablePublishBand]
        if let frame {
            sortedNonLive = nonLive.sorted { lhs, rhs in
                let lhsCoverage = coverage(of: frame, in: lhs.id)
                let rhsCoverage = coverage(of: frame, in: rhs.id)
                if lhsCoverage != rhsCoverage { return lhsCoverage > rhsCoverage }
                let lhsIndex = destinations.firstIndex(of: lhs.id) ?? Int.max
                let rhsIndex = destinations.firstIndex(of: rhs.id) ?? Int.max
                return lhsIndex < rhsIndex
            }
        } else {
            sortedNonLive = nonLive
        }
        return live + sortedNonLive + (photosBand.armed ? [] : [photosBand])
    }

    /// THE SMALL STOP'S SET — what the fit-to-content STREAMS panel shows before the handle is opened
    /// (spec: docs/design/light-table-streams-panel-fit-to-content-spec.md, "The default set").
    ///
    /// Three things, in `validBands` order (live first, then coverage descending, My Photos last when unarmed):
    ///   1. LIVE destinations — every armed Click, plus My Photos when it is armed. Non-negotiable: flick-to-
    ///      publish sends into the armed streams, so an armed destination that is not on screen is a photo the
    ///      photographer can publish into a Click they cannot see.
    ///   2. CANDIDATES — un-armed Clicks with recognised faces in THIS photo (`isCandidate`). Part of the
    ///      default set, NOT an opt-in mode: the green count on an un-armed chip is the app saying *this photo
    ///      has faces for a Click you have not switched on*, and a signal that only fires when you go looking
    ///      for it is not a signal.
    ///   3. MY PHOTOS — always present, positioned by the existing ordering rules.
    ///
    /// Everything else — a streaming Click with no faces in this photo and no arm on it — is one tap away at the
    /// expanded stop.
    func defaultBands(for frame: LightTableFrame?) -> [LightTablePublishBand] {
        defaultBands(from: validBands(for: frame), frame: frame)
    }

    /// The default-set filter over an ALREADY-COMPUTED roster. The panel needs both the full roster (for the
    /// expanded stop and the handle's hidden count) and the default set in the same render pass; taking the
    /// roster as a parameter keeps `validBands` — which sorts by coverage, so it is not free — to one call.
    func defaultBands(from bands: [LightTablePublishBand],
                      frame: LightTableFrame?) -> [LightTablePublishBand] {
        bands.filter { $0.armed || $0.isMyPhotos || isCandidate($0, frame: frame) }
    }

    /// How many destinations the small stop is hiding — the handle's collapsed label ("6 more"). Zero means the
    /// small stop already shows everything, and the handle greys out rather than reading "0 more".
    ///
    /// Takes the roster for the same reason `defaultBands(from:frame:)` does: the panel already holds it, and
    /// `validBands` sorts by coverage, so a convenience overload that recomputed it would be a third sort per
    /// render in exchange for one shorter call site.
    func hiddenBandCount(from bands: [LightTablePublishBand], frame: LightTableFrame?) -> Int {
        max(0, bands.count - defaultBands(from: bands, frame: frame).count)
    }

    private var myPhotosBand: LightTablePublishBand {
        LightTablePublishBand(id: myPhotosID, name: "My Photos", isMyPhotos: true,
                              armed: armedClicks.contains(myPhotosID), hasFaces: false)
    }

    func isMyPhotos(_ id: UUID) -> Bool { id == myPhotosID }

    /// True when there are NO streaming Click destinations — only My Photos is valid, and the rack shows the
    /// inert "No Click to publish into" placeholder (§13.2 fail-closed).
    func isZeroClick(_ frame: LightTableFrame?) -> Bool {
        _ = frame
        return streamingClickIDs.filter { !isFamilyClick($0) }.isEmpty
    }

    /// True for the NOTHING-LIVE empty state: streaming destinations exist, but nothing is armed.
    ///
    /// A DIFFERENT STATE FROM `isZeroClick`, and new copy goes with it. Fit-to-content makes "you have Clicks,
    /// none of them are armed" a normal and common state — it is the state of every first run — and the panel
    /// had no copy for it, because the only empty state it handled was zero-Click, which means something else
    /// entirely (no destinations exist at all). Zero-Click says nothing about choosing a Click because there is
    /// no Click to choose; this one is a nudge with a next action in it.
    ///
    /// Reads the EFFECTIVE armed set (`armedClicks`), not the durable intent, so a Click whose streaming was
    /// turned off elsewhere counts as not-live here exactly as it does on the chips.
    func isNothingLive(_ frame: LightTableFrame?) -> Bool {
        !isZeroClick(frame) && armedClicks.isEmpty
    }

    /// RED state for `band` on `frame` (INV-2): armed, but this photo has zero recognised faces for it.
    /// Advisory only — it still publishes. Never true for My Photos (a save, not a recognition target).
    func isArmedButEmpty(_ band: LightTablePublishBand, frame: LightTableFrame?) -> Bool {
        guard !band.isMyPhotos, band.armed, let frame else { return false }
        return coverage(of: frame, in: band.id) == 0
    }

    /// A CANDIDATE for `frame`: an un-armed Click that this photo has recognised faces for.
    ///
    /// LOAD-BEARING as of the fit-to-content STREAMS panel — this is the predicate that decides which un-armed
    /// Clicks appear at the panel's small stop (`defaultBands`), so it sits on the same surface as the armed set
    /// and is unit-tested rather than assumed. It was declared and called from nowhere before that.
    ///
    /// NOT THE SAME PREDICATE AS THE CHIP'S GREEN (INV-2), and the two must not be "unified". `StreamChip`'s
    /// green branch is `coverage > 0` ALONE — it fires on an ARMED chip with faces too, which is a SUPERSET of
    /// this. Folding one into the other would change chip colours, and INV-2 freezes them.
    func isCandidate(_ band: LightTablePublishBand, frame: LightTableFrame?) -> Bool {
        guard !band.isMyPhotos, !band.armed, let frame else { return false }
        return coverage(of: frame, in: band.id) > 0
    }

    // MARK: Coverage (on-device; the candidate/empty driver)

    /// Coverage of Click `click` for `frame` (§13.2): the count of this photo's recognised subjects who are
    /// sharing-ON in `click` — the faces that would actually stay CLEAR in `click`'s published copy. SYNC (hot
    /// render path); reads ONLY the cached `distributeCache`. FAIL-CLOSED: a face is counted iff it is a
    /// recognised match, NOT hidden, carries a REAL server person id, AND that person's cached flag for THIS
    /// Click is an explicit `true`. An unknown/absent person id, a Click missing from the cache (read not yet
    /// landed / failed), or a flag that is not `true` is NOT counted — so coverage can only ever UNDER-count
    /// (never present a sharing-off child as clear). This drives the chip count, the green/red/grey band colour,
    /// and `StreamCapture.coverageByClick`.
    func coverage(of frame: LightTableFrame, in click: UUID) -> Int {
        let distribute = distributeCache[click] ?? [:]   // absent Click → empty map → nothing counts (fail-closed)
        return frame.faces.filter { face in
            guard face.isMatch, !face.isHidden, let personID = face.personID else { return false }
            return distribute[personID] == true
        }.count
    }

    /// The kept-clear (sharing-ON) recognised subject person ids of `frame` for Click `click` — the SAME face
    /// set `coverage(of:in:)` counts, but as the id LIST the relay's `p_subject_person_ids` needs (the `'mine'`
    /// receive-scope gate delivers a blob to a member only if they guardian one of its subjects, so a publish
    /// with no subjects reaches no 'mine'-scope member). Byte-for-byte the same predicate as `coverage` —
    /// recognised match, NOT hidden, a REAL server person id, AND that person's cached flag for THIS Click is an
    /// explicit `true` — over the same cached `distributeCache` read, so `subjectIDs(...).count == coverage(...)`
    /// always holds and the id list never disagrees with the chip. FAIL-CLOSED + de-duped (one id per subject).
    func subjectIDs(of frame: LightTableFrame, in click: UUID) -> [PersonID] {
        let distribute = distributeCache[click] ?? [:]   // absent Click → empty map → no subjects (fail-closed)
        var seen = Set<PersonID>()
        var out: [PersonID] = []
        for face in frame.faces {
            guard face.isMatch, !face.isHidden, let personID = face.personID else { continue }
            guard distribute[personID] == true else { continue }
            if seen.insert(personID).inserted { out.append(personID) }
        }
        return out
    }

    // MARK: Sticky arming (INV-1 — keyed by identity, NEVER reset per frame)

    /// Track which frame is centred — for coverage display + flick validity ONLY. Does NOT touch the sticky
    /// armed set (that is the cross-photo contamination guard's whole point, reversed from the old pre-arm).
    /// ALSO refreshes the cached per-Click distribute map for ALL streaming destination Clicks, so the sync
    /// `coverage()` on the hot render path always reads a fresh-enough cache without ever blocking (the read is
    /// async + off the render). Until a Click's read lands it is absent from the cache → counts ZERO coverage
    /// (fail-closed: an unread Click reads as "no one cleared", never as everyone-clear).
    func setCurrentFrame(_ frame: LightTableFrame?) {
        currentFrameID = frame?.id
        refreshDistribute(for: frame)
    }

    /// Refresh `distributeCache` for every streaming-on destination Click from the async `distributeByClick`
    /// read, off the hot path. Cancels any in-flight refresh so a stale read never clobbers a newer centred frame.
    /// Each Click writes into the cache as its read lands — but ONLY a SUCCESSFUL read may replace a Click's
    /// map (including a successful read that is genuinely empty: "nobody consented" is valid data). A FAILED
    /// read (nil) NEVER overwrites: the last-known-good map is kept and the Click is marked stale
    /// (`distributeStaleClicks`), so a transient error during a photo re-centre can't clobber a good map and
    /// re-blur a true member. A Click that has never successfully loaded stays ABSENT (fail-closed: zero
    /// coverage, every subject obscured) until its first successful read.
    private func refreshDistribute(for frame: LightTableFrame?) {
        guard frame != nil else { return }
        refreshDistributeForStreamingDestinations()
    }

    private func refreshDistributeForStreamingDestinations() {
        distributeRefreshTask?.cancel()
        guard currentFrameID != nil else { return }
        let clicks = streamingClickIDs.filter { !isFamilyClick($0) }
        guard !clicks.isEmpty else { return }
        distributeRefreshTask = Task { [weak self] in
            self?.distributeRefreshesInFlight += 1
            defer { self?.distributeRefreshesInFlight -= 1 }
            for clickID in clicks {
                guard let self else { return }
                let map = await self.distributeByClick(clickID)
                if Task.isCancelled { return }
                if let map {
                    self.distributeCache[clickID] = map           // SUCCESS (possibly genuinely empty) replaces
                    self.distributeStaleClicks.remove(clickID)
                } else {
                    self.distributeStaleClicks.insert(clickID)    // FAILURE never overwrites — keep last-known-good
                }
            }
        }
    }

    /// Toggle a band's STICKY armed state. Arming sticks across photos; disarming sticks until re-armed.
    /// My Photos is armable the same way (its valid for any frame). Only valid bands toggle.
    func toggleArm(_ id: UUID, for frame: LightTableFrame?) {
        let valid = Set(validBands(for: frame).map(\.id))
        guard valid.contains(id) else { return }
        if armedIntent.contains(id) { armedIntent.remove(id) } else { armedIntent.insert(id) }
        armedStore.save(armedIntent)   // K28: persist the durable intent on every arm/disarm change
    }

    /// Set (radio) which destination is being viewed through its lens. Passing nil — or the id already
    /// viewed — returns to your copy. Ignores an id that is not a valid band right now (no phantom lens).
    /// Viewing NEVER arms (orthogonal to `armedIntent`). A destination's own render is the lens; My Photos
    /// is a valid view too (its outgoing copy IS your copy — the identity lens — but it stays selectable so
    /// the radio is uniform).
    func setViewing(_ id: UUID?, for frame: LightTableFrame?) {
        guard let id else { viewingDestinationID = nil; return }
        if viewingDestinationID == id { viewingDestinationID = nil; return }   // re-activate -> your copy
        let valid = Set(validBands(for: frame).map(\.id))
        guard valid.contains(id) else { return }
        viewingDestinationID = id
    }

    /// Toggle a destination's lens (the chip-body tap). Same radio semantics as `setViewing`.
    func toggleViewing(_ id: UUID, for frame: LightTableFrame?) {
        setViewing(id, for: frame)
    }

    /// True when the table is currently showing `id`'s outgoing render.
    func isViewing(_ id: UUID) -> Bool { viewingDestinationID == id }

    /// The active lens's display name, or nil when your copy ("As Taken") is shown. Feeds the corner lens
    /// label on the photo (chip-polish package, 2026-07-08 — the old top "Viewing ..." caption is gone).
    var activeLensName: String? {
        viewingDestinationID.map { name(for: $0) }
    }

    /// Live-update streaming destination bands when the hub toggles streaming or `refreshRoster()` lands.
    /// Refreshes distribute reads for the new destinations. K28: the durable `armedIntent` is DELIBERATELY NOT
    /// pruned here — a destination that drops off (whether the user really left the Click, or a transient K14
    /// offline gate has emptied the active streaming targets) falls out of the EFFECTIVE `armedClicks` on its
    /// own (it is a computed intersection with the live destinations), while the intent survives so it
    /// re-applies the instant the destination returns. A Click the user genuinely left never matches a valid
    /// destination again, so it stays dormant in the intent and is silently dropped from every effective read
    /// (no leak, no surprise arm).
    func updateStreamingDestinations(_ ids: [UUID]) {
        guard ids != streamingClickIDs else { return }
        streamingClickIDs = ids
        // A lens onto a destination that has dropped off (streaming toggled off, or the Click left) returns
        // to your copy — never a lens onto a vanished destination.
        if let viewing = viewingDestinationID, viewing != myPhotosID, !ids.contains(viewing) {
            viewingDestinationID = nil
        }
        refreshDistributeForStreamingDestinations()
    }

    func isArmed(_ id: UUID) -> Bool { armedClicks.contains(id) }

    /// Build 1115: resolves a band id (a Click id, or the My Photos pseudo-id) to its display name — used by
    /// the rack to title the tap-on-red-icon failure popup. My Photos resolves to "My Photos"; a Click id
    /// resolves through the host `clickName` closure (the SAME source the bands + provenance report use, so
    /// the popup title agrees with the chip label). Public so `PublishBandRack` can read it from `model`.
    func name(for bandID: UUID) -> String {
        bandID == myPhotosID ? "My Photos" : clickName(bandID)
    }

    /// The visual lane (0…2) an in-flight band's glyphs ride in the unified streams panel.
    func visualLane(for band: UUID) -> Int { bandVisualLane[band] ?? 0 }

    /// Assign the next round-robin lane for `band` when a publish starts. Each lane holds at most two
    /// in-flight photos; skips full lanes. Reuses the band's lane while it still has active glyphs.
    private func assignVisualLane(for band: UUID) {
        if bandVisualLane[band] != nil { return }
        var laneCounts = Array(repeating: 0, count: Self.visualLaneCount)
        for (b, glyphs) in flowing {
            guard let lane = bandVisualLane[b] else { continue }
            let active = glyphs.filter { $0.phase != .delivered && $0.phase != .failed }.count
            laneCounts[lane] += active
        }
        var chosen = roundRobinLane
        for _ in 0..<Self.visualLaneCount {
            if laneCounts[chosen] < 2 { break }
            chosen = (chosen + 1) % Self.visualLaneCount
        }
        bandVisualLane[band] = chosen
        roundRobinLane = (chosen + 1) % Self.visualLaneCount
        activeVisualLanes.insert(chosen)
    }

    /// Drop lane assignments once a band has no in-flight glyphs; collapse empty lanes.
    private func refreshActiveVisualLanes() {
        var lanesInUse = Set<Int>()
        var stillMapped: [UUID: Int] = [:]
        for (band, glyphs) in flowing {
            let active = glyphs.contains { $0.phase != .delivered && $0.phase != .failed }
            guard active, let lane = bandVisualLane[band] else { continue }
            lanesInUse.insert(lane)
            stillMapped[band] = lane
        }
        bandVisualLane = stillMapped
        activeVisualLanes = lanesInUse
    }

    // MARK: The downward flick — Publish to the CURRENT sticky armed set (no re-derive at flick time)

    /// Dispatch the current photo to every band that is BOTH sticky-armed AND a valid target for this photo.
    /// Returns false (and fires the fail-loud path) when nothing is armed-and-valid, so the view can spring
    /// the photo back. Click bands publish through the relay (real upload, real progress); the My Photos band
    /// routes through the leak-boundary save. A multi-band flick shares ONE idempotency batch (PROTOCOL §11.14).
    ///
    /// SETTLED — A MANUAL RE-FLICK AFTER A PARTIAL FAILURE MAY DUPLICATE. DO NOT "FIX" THIS. Flick to Clicks
    /// A + B where A delivers and B fails: the delivery tally resolves as an aggregate FAILURE, so the photo
    /// returns to the strip even though A already has it. The `batch` minted below is a fresh `UUID()` per
    /// flick — exactly what makes the §11.14 server-side idempotency key dedupe retries WITHIN one dispatch,
    /// and exactly what defeats it ACROSS a new one. So a user who re-flicks by hand sends A a second copy.
    ///
    /// Carl's decision, 2026-07-26: the RETRY SHEET is the sanctioned path (it reuses the original batch, so
    /// the server dedupes and only B is re-sent), and a duplicate arriving at A from a manual re-flick is
    /// ACCEPTED. The alternative — persisting per-destination delivery state across flicks so a re-flick could
    /// skip A — trades a cosmetic duplicate for durable per-Click publish bookkeeping, where a stale
    /// "already delivered" record would SKIP a destination that never actually received the photo. A duplicate
    /// is visible and removable; a silent non-delivery is neither. Deliberate: do not add cross-flick dedup.
    @discardableResult
    func flickPublish(_ frame: LightTableFrame, photoRect: CGRect? = nil) -> Bool {
        // `photoRect` (build 902): the flicked photo's on-screen rect, snapshotted by the host at flick time —
        // frozen onto the teleport so the DRAIN survives the OPTIMISTIC removal of the frame from the strip.
        // The valid targets for THIS photo, in band order. NEVER recompute arming here — just intersect the
        // sticky armed set with what this photo can actually receive (the INV-1 flick-time-wipe fix).
        // A9x — THE LEAK BOUNDARY, first thing and before any target is computed. A clip being re-developed
        // because the rule tightened still has its OLD, looser render on disk; that is what would go out.
        guard !isDeveloping(frame) else {
            // FAIL LOUD, same shape as the no-armed rejection below.
            rejectionPulse &+= 1
            flash("Still developing — this one can go out when it's done")
            Haptics.cutTear()
            return false
        }

        let validClickTargets: [UUID] = streamingClickIDs.filter { !isFamilyClick($0) && armedClicks.contains($0) }
        let savesToPhotos = armedClicks.contains(myPhotosID)

        guard !validClickTargets.isEmpty || savesToPhotos else {
            // FAIL LOUD — never a silent no-op. The view bounces; here we set the caption + bump the pulse.
            rejectionPulse &+= 1
            flash("Pick a stream to publish to")
            Haptics.cutTear()   // the one rejection cue (rigid) — distinct from the keep-landed publish cue
            return false
        }

        let batch = UUID()
        // Capture the first-publish set BEFORE marking these Clicks confirmed, so the blast-radius confirm
        // (resolved async on server ack) still reads "first publish" for a Click whose flick we just fired.
        let firstTime: Set<UUID> = Set(validClickTargets.filter { !confirmedClicks.contains($0) })
        confirmedClicks.formUnion(firstTime)

        // Build 901: seed the delivery tally for THIS frame — one outstanding count per armed destination
        // (each Click stream + My Photos if armed). The frame is CONSUMED (removed from the table) only when
        // ALL of these are really delivered; any failure/cancel keeps it. A fresh flick replaces any prior
        // tally for the same frame.
        let destinationCount = validClickTargets.count + (savesToPhotos ? 1 : 0)
        deliveryTallies[frame.id] = DeliveryTally(remaining: destinationCount, anyFailed: false)

        // Dispatch each armed Click as its OWN cancellable upload, so the flowing glyph can pace against real
        // progress AND a grabbed-back glyph cancels just that upload. The glyph spawns TELEPORTING (build 898):
        // the relay/seal Task starts now (off-main seal), while the teleport entry animation runs over it.
        for clickID in validClickTargets {
            startPublish(frame: frame, into: clickID, batch: batch, firstTime: firstTime.contains(clickID))
        }

        // My Photos (the leak-boundary save) now gets the SAME travelling glyph + border-trace as a stream —
        // but SIMULATED (it is a local Apple Photos save, no network, no real byte progress). The sim paces
        // the animation; the REAL save outcome gates departure (see startMyPhotosSave).
        if savesToPhotos {
            startMyPhotosSave(frame: frame)
        }

        // Build 898: drive the TELEPORT entry — the photo drains into each armed lane's middle, lock-synced to
        // the bottom-up reconstitution of the glyph there. Targets = every armed destination (Click lanes +
        // My Photos if armed). At p==1 the glyphs flip non-teleporting and take over in their lanes.
        let targets = validClickTargets + (savesToPhotos ? [myPhotosID] : [])
        startTeleport(frameID: frame.id, targetBandIDs: targets, photoRect: photoRect)
        // A80 — LAST, so it cannot be overwritten by anything above it, and only on a flick that really
        // dispatched: the rejection path above has its own caption and this would have stolen the slot.
        announceSoundIfCarried(frame)
        return true
    }

    /// Build 898: drive the publish teleport — one `p:0→1` over `teleportDuration` that BOTH the photo drain
    /// and the per-lane bottom-up reconstitution read (lock-sync). At completion, clear the drive and flip
    /// every still-teleporting glyph for this frame to non-teleporting so it appears at its lane middle and
    /// picks up the live 897 phase. A NEW armed flick replaces an in-flight teleport (its glyphs are fresh).
    private func startTeleport(frameID: UUID, targetBandIDs: [UUID], photoRect: CGRect?) {
        teleportTask?.cancel()
        // Build 901: stamp the wall-clock start so the overlay drives `p` LIVE off the TimelineView clock (the
        // sim showed the per-tick model drive did NOT animate the captured `p`). The task is now ONLY the
        // completion timer: wait the duration, fire `finishTeleport` (the single end-of-teleport source).
        teleport = LightTableTeleport(id: UUID(), frameID: frameID, targetBandIDs: targetBandIDs,
                                      startedAt: CFAbsoluteTimeGetCurrent(), duration: teleportDuration,
                                      frozenPhotoRect: photoRect, p: 0)
        teleportTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(self.teleportDuration * 1_000_000_000))
            if Task.isCancelled { return }
            self.finishTeleport(frameID: frameID)
        }
    }

    /// Teleport done: drop the drive and reveal every still-teleporting glyph for this frame AT its lane middle.
    private func finishTeleport(frameID: UUID) {
        teleport = nil
        for (band, glyphs) in flowing {
            for (i, g) in glyphs.enumerated() where g.frameID == frameID && g.teleporting {
                flowing[band]?[i].teleporting = false
            }
        }
        // Build 908: the in-place drain has fully completed. Signal the host to HEAL the strip NOW — via the
        // PROVEN `disablesAnimations` swap (centering-safe). The slot was held open + centred for the whole drain.
        onTeleportEnd(frameID)
    }

    /// Build 901: one armed destination for `frameID` resolved. `success` is its REAL outcome — a Click
    /// stream's server-ack (true) / fail-loud or catch-cancel (false), or the My Photos save's Bool. When the
    /// LAST outstanding destination resolves, fire `onPublishOutcome` exactly once with the AGGREGATE: success
    /// iff EVERY destination succeeded. The host consumes the frame on aggregate-success, restores it on
    /// failure. HARD INVARIANT: a frame is only consumed once delivered to ALL its armed destinations.
    private func resolveDelivery(frameID: UUID, success: Bool) {
        guard var tally = deliveryTallies[frameID] else { return }
        if !success { tally.anyFailed = true }
        tally.remaining -= 1
        if tally.remaining <= 0 {
            deliveryTallies[frameID] = nil
            onPublishOutcome(frameID, !tally.anyFailed)
        } else {
            deliveryTallies[frameID] = tally
        }
    }

    /// My Photos travelling glyph (build 891; in-lane 3-beat reshape build 911): visually consistent with a
    /// stream upload, but driven by a SIMULATED schedule (no network, no real bytes). HONESTY: the schedule
    /// paces the ANIMATION ONLY — it never simulates the outcome. The real `saveToMyPhotos` runs in PARALLEL;
    /// the glyph departs only after the full simulated schedule has elapsed AND the save actually SUCCEEDED.
    /// On a save FAILURE the schedule aborts → the glyph freezes + error badge + fail-loud, never departs as
    /// if saved.
    ///
    /// Build 911 — the IN-LANE 3-beat shape that runs AFTER the SEPARATE teleport entry (the ~0.5s drain +
    /// bottom-up reconstitution; `teleporting` flips false when `finishTeleport` fires). Because that entry is
    /// the teleport, this task FIRST waits out `teleportDuration` so none of the three beats overlap the drain:
    ///   1. PREP  (`myPhotosPrepDuration`, 0.5s) — `.sealing` so the glyph chases the comet (indeterminate),
    ///      mirroring a stream lane's seal, before the determinate fill starts. (Streams seal for real off-main;
    ///      My Photos has no seal, so this is a pure visual prep beat.)
    ///   2. TRAVEL (`myPhotosSimDuration`, 1.5s) — `.uploading`, the determinate border-trace 0→1 fill.
    ///   3. ACK   (`myPhotosAckDuration`, 0.5s)  — `.chasing` (full border + lapping comet), mirroring a stream's
    ///      awaiting-ack beat, before departure.
    /// DEPART is GATED on the REAL save: success → depart after the ack; failure → freeze + error (fail-loud).
    private func startMyPhotosSave(frame: LightTableFrame) {
        let band = myPhotosID
        let glyphID = UUID()
        // TELEPORTING (build 898): same teleport entry as a stream lane — the photo drains + reconstitutes into
        // the lane middle over `teleportDuration`. Spawn `.sealing` so that the MOMENT the teleport reveals the
        // glyph it is in the PREP (chase) beat, not a static fill — the in-lane 0.5/1.5/0.5 schedule below then runs.
        assignVisualLane(for: band)
        flowing[band, default: []].append(
            LightTableFlowingGlyph(id: glyphID, frameID: frame.id, phase: .sealing, teleporting: true))

        let task = Task { [weak self] in
            guard let self else { return }
            // Kick the REAL save in parallel — it is fast/local, so it almost always finishes well before the
            // simulated schedule does. We await its TRUE result below to gate departure (never a fake success).
            let saveResult = Task { await self.saveToMyPhotos(frame.id) }

            // 0) Wait out the SEPARATE teleport entry (the drain/reconstitution) so the in-lane beats start only
            //    once the glyph has landed — the prep is AFTER the teleport, not during it (Carl, build 911).
            try? await Task.sleep(nanoseconds: UInt64(self.teleportDuration * 1_000_000_000))
            if Task.isCancelled { return }
            if saveResult.isCancelled { return }

            // 1) PREP (0.5s): hold in the `.sealing` chase — a "preparing" beat before the fill. The glyph already
            //    spawned `.sealing`; just hold for the prep duration so the determinate fill doesn't start at once.
            try? await Task.sleep(nanoseconds: UInt64(self.myPhotosPrepDuration * 1_000_000_000))
            if Task.isCancelled { return }

            // 2) TRAVEL (1.5s): flip to the determinate fill and pace the SIMULATED border-trace 0→1. Stepped on a
            //    short tick so the border eases smoothly. If the real save has already FAILED, abort the ramp.
            self.beginSimFill(glyphID, in: band)
            let steps = 60
            let perStep = self.myPhotosSimDuration / Double(steps)
            for s in 1...steps {
                if Task.isCancelled { return }                 // caught back mid-travel → render already removed
                if saveResult.isCancelled { break }
                try? await Task.sleep(nanoseconds: UInt64(perStep * 1_000_000_000))
                self.setSimProgress(glyphID, in: band, to: Double(s) / Double(steps))
            }

            // The simulated travel is done; now resolve on the REAL save outcome (already settled by now).
            let ok = await saveResult.value
            if ok {
                self.setSimProgress(glyphID, in: band, to: 1)
                // 3) ACK (0.5s): enter the `.chasing` confirmation beat (full border + lapping comet), then depart.
                //    APPLE-PHOTOS ONLY — the streams use the shorter shared `departureBeat`. Still GATED on the
                //    real save success above; a failure took the fail-loud branch below and never reaches here.
                self.beginAck(glyphID, in: band)
                self.flash("Saved to My Photos")
                Haptics.keepLanded()
                self.resolveDelivery(frameID: frame.id, success: true)   // build 901
                try? await Task.sleep(nanoseconds: UInt64(self.myPhotosAckDuration * 1_000_000_000))
                self.markDelivered(glyphID, in: band, blob: nil)         // flip `.delivered` → glide off to endX
                // Let the 0.3s glide-to-edge render (the renderer eases x on `.delivered`) before removing.
                try? await Task.sleep(nanoseconds: 300_000_000)
                self.depart(glyphID, in: band)
            } else {
                // FAIL LOUD: the save did not write — freeze the glyph + error badge, never depart.
                let detail = self.makeFailureDetail(error: nil, glyphID: glyphID, band: band, frameID: frame.id,
                                                    myPhotosSaveFailed: true)
                self.markFailed(glyphID, in: band, detail: detail)
                Haptics.cutTear()
                self.resolveDelivery(frameID: frame.id, success: false)   // build 901 — keep the photo
            }
        }
        attachTask(task, to: glyphID, in: band)
    }

    /// Launch one publish upload into `clickID`: spawn the glyph at the upstream edge, drive its drift/ring
    /// from REAL byte progress, and depart it ONLY on the relay's success result (server ack). Fail-loud
    /// freezes the glyph in place. The glyph holds the spawning `Task` so a catch can cancel the upload.
    private func startPublish(frame: LightTableFrame, into clickID: UUID, batch: UUID, firstTime: Bool,
                              trimToDistributionCap: Bool = false) {
        let glyphID = UUID()   // a local render handle until the server mints the real BlobID
        // Spawn IMMEDIATELY on the flick in `.sealing` (build 897): the off-main seal runs while the glyph
        // chases the comet, so it is never static during sealing. The first real onProgress byte flips it to
        // `.uploading` (the determinate fill). This is why the seal is off the main actor — so this animates.
        // TELEPORTING (build 898): the teleport overlay draws the glyph reconstituting at the lane middle until
        // the teleport completes; the lane traveler render skips it until then. The seal runs underneath.
        assignVisualLane(for: clickID)
        let glyph = LightTableFlowingGlyph(id: glyphID, frameID: frame.id, phase: .sealing, teleporting: true)
        flowing[clickID, default: []].append(glyph)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                // Real upload + real progress. The glyph's drift + ring track `setProgress`; the relay only
                // returns once the bytes are on the server (the true two-ticks).
                let blob = try await self.relay.publishStreamBlob(
                    capture: self.streamCapture(for: frame, into: clickID,
                                                trimToDistributionCap: trimToDistributionCap),
                    into: clickID,
                    publishBatchID: batch,
                    onProgress: { [weak self] p in
                        Task { @MainActor in self?.setProgress(glyphID, in: clickID, to: p) }
                    })
                // Departed = server confirmed receipt. Settle the ring full, hold the final beat, then exit.
                self.setProgress(glyphID, in: clickID, to: 1)
                self.markDelivered(glyphID, in: clickID, blob: blob)
                self.announceDelivered(into: clickID, firstTime: firstTime)
                Haptics.keepLanded()
                self.resolveDelivery(frameID: frame.id, success: true)   // build 901 — server ack'd
                try? await Task.sleep(nanoseconds: UInt64(self.departureBeat * 1_000_000_000))
                self.depart(glyphID, in: clickID)
            } catch is CancellationError {
                // The user caught it mid-upload — the glyph render is already removed by the catch handler.
                // Nothing reached the server (cooperative cancellation aborted the URLSession task). NOT
                // delivered → keep the photo (build 901: a cancel counts as a failed destination).
                self.resolveDelivery(frameID: frame.id, success: false)
            } catch StreamRelayError.videoOverDistributionCap where frame.isVideo && !frame.isLivePhoto
                        && !trimToDistributionCap {
                // NOT a failure: the clip is longer than a Stream allows. Nothing reached the server (the seal
                // throws before the upload slot is requested). Present the honest first-N-seconds gate ONCE for
                // this frame (deduped across a multi-Click flick) and keep the photo on the table — the full clip
                // is untouched in the pocket and, if My Photos was armed, saved there in full. No red error badge.
                self.presentVideoCapGateIfNeeded(frame: frame)
                self.flowing[clickID]?.removeAll { $0.id == glyphID }
                self.refreshActiveVisualLanes()
                self.resolveDelivery(frameID: frame.id, success: false)   // keep the photo
            } catch {
                // FAIL LOUD — freeze the glyph where the bytes stopped; it does NOT slide off (that would
                let detail = self.makeFailureDetail(error: error, glyphID: glyphID, band: clickID,
                                                    frameID: frame.id)
                self.markFailed(glyphID, in: clickID, detail: detail)
                Haptics.cutTear()
                self.resolveDelivery(frameID: frame.id, success: false)   // build 901 — keep the photo
            }
        }
        // Stamp the cancellation handle onto the glyph so a catch can abort the in-flight upload.
        attachTask(task, to: glyphID, in: clickID)
    }

    private func announceDelivered(into clickID: UUID, firstTime: Bool) {
        if firstTime, let n = blastRadius[clickID] {
            flash("Published → \(clickName(clickID))  ·  goes to the \(n) subscribing members of \(clickName(clickID))")
        } else {
            flash("Published → \(clickName(clickID))")
        }
    }

    /// Build the relay's `StreamCapture` for this frame + target Click. The publish byte path (in
    /// `SupabaseStreamRelayApiClient`) resolves the frame's sealed obscured bytes + subjects from the pocket
    /// by capture id — which is `frame.id` — so the capture id must be the frame id.
    private func streamCapture(for frame: LightTableFrame, into click: UUID,
                               trimToDistributionCap: Bool = false) -> StreamCapture {
        let coverageClickIDs = Array(Set(streamingClickIDs.filter { !isFamilyClick($0) } + [click]))
        return StreamCapture(id: frame.id,
                      contributingClickIDs: frame.contributingClickIDs,
                      coverageByClick: Dictionary(uniqueKeysWithValues:
                        coverageClickIDs.map { ($0, coverage(of: frame, in: $0)) }),
                      // The per-Click kept-clear subject ids — the SAME face set the coverage counts, so the
                      // relay's `p_subject_person_ids` (and the `'mine'` delivery gate) agree with the chip. The
                      // client picks the published Click's list at publish time (`subjectPersonIDs(in:)`).
                      subjectPersonIDsByClick: Dictionary(uniqueKeysWithValues:
                        coverageClickIDs.map { ($0, subjectIDs(of: frame, in: $0)) }),
                      faceCount: frame.faces.count,
                      renderSeed: abs(frame.id.hashValue % 7),
                      trimToDistributionCap: trimToDistributionCap)
    }

    // MARK: Glyph state transitions (progress / delivered / failed / depart)

    private func setProgress(_ glyphID: UUID, in band: UUID, to p: Double) {
        guard var glyphs = flowing[band], let i = glyphs.firstIndex(where: { $0.id == glyphID }) else { return }
        // Accept progress while SEALING (the first real byte ends the seal chase) or UPLOADING; frozen /
        // delivered / chasing glyphs ignore late callbacks.
        guard glyphs[i].phase == .sealing || glyphs[i].phase == .uploading else { return }
        // SEAL → UPLOAD transition (build 897): the FIRST real upload byte (p > 0, i.e. the URLSession has
        // started pushing) flips the seal CHASE into the determinate FILL. A p == 0 callback (rare) is
        // ignored for the transition — the glyph keeps chasing until real bytes move.
        if glyphs[i].phase == .sealing {
            guard p > 0 else { flowing[band] = glyphs; return }
            glyphs[i].phase = .uploading
        }
        glyphs[i].progress = min(max(p, glyphs[i].progress), 1)   // monotone
        // All bytes are on the wire but the relay hasn't acked yet: enter the indeterminate CHASE so the
        // honest send→confirm gap reads as "confirming", never STUCK. The full border stays at 1; the rack
        // laps a brighter comet over it. The upload task is still in-flight (mid-await), so a catch can still
        // cancel — we keep `.task`. `.delivered` / `.failed` resolve it; it never spins on a dead upload.
        if glyphs[i].progress >= chaseThreshold {
            glyphs[i].progress = 1
            glyphs[i].phase = .chasing
        }
        flowing[band] = glyphs
    }

    /// Drive the SIMULATED My Photos border-trace (build 891). Like `setProgress` but it NEVER enters the
    /// chase — a local save has no server ack to await, so the ramp just fills the determinate border. Stays
    /// `.uploading` until the real-save outcome resolves it (`markDelivered` / `markFailed`). A frozen/failed
    /// glyph ignores late ticks.
    private func setSimProgress(_ glyphID: UUID, in band: UUID, to p: Double) {
        guard var glyphs = flowing[band], let i = glyphs.firstIndex(where: { $0.id == glyphID }) else { return }
        guard glyphs[i].phase == .uploading else { return }
        glyphs[i].progress = min(max(p, glyphs[i].progress), 1)   // monotone
        flowing[band] = glyphs
    }

    /// Build 911: end the My Photos PREP beat — flip `.sealing` (chase comet) → `.uploading` (determinate fill)
    /// so the simulated border-trace can begin. The My Photos sim has no real byte to trip the seal→upload
    /// transition in `setProgress`, so this explicit flip is the in-lane schedule's equivalent. No-op if the
    /// glyph was caught/failed in the meantime.
    private func beginSimFill(_ glyphID: UUID, in band: UUID) {
        guard var glyphs = flowing[band], let i = glyphs.firstIndex(where: { $0.id == glyphID }) else { return }
        guard glyphs[i].phase == .sealing else { return }
        glyphs[i].phase = .uploading
        flowing[band] = glyphs
    }

    /// Build 911: enter the My Photos ACK beat — flip the filled `.uploading` glyph to `.chasing` (full border +
    /// lapping comet) for the confirmation hold before departure, mirroring a stream's awaiting-ack beat. The
    /// real save already SUCCEEDED at the call site (this is the success branch); the chase is purely the visual
    /// closing beat. No-op if the glyph was caught/failed in the meantime.
    private func beginAck(_ glyphID: UUID, in band: UUID) {
        guard var glyphs = flowing[band], let i = glyphs.firstIndex(where: { $0.id == glyphID }) else { return }
        guard glyphs[i].phase == .uploading else { return }
        glyphs[i].progress = 1
        glyphs[i].phase = .chasing
        flowing[band] = glyphs
    }

    /// Mark a glyph delivered. `blob` is the relay's confirmed receipt for a STREAM upload (its BlobID +
    /// CAS version become the durable Retract handle); it is `nil` for the My Photos LOCAL save, which has
    /// no relay blob — a caught-in-the-departure-window My Photos glyph just clears its local render.
    private func markDelivered(_ glyphID: UUID, in band: UUID, blob: PublishedBlob?) {
        guard var glyphs = flowing[band], let i = glyphs.firstIndex(where: { $0.id == glyphID }) else { return }
        glyphs[i].phase = .delivered
        glyphs[i].progress = 1
        glyphs[i].blobID = blob?.id
        glyphs[i].version = blob?.version ?? 0
        glyphs[i].task = nil   // settled — the in-band catch can no longer cancel
        flowing[band] = glyphs
    }

    private func markFailed(_ glyphID: UUID, in band: UUID, detail: LightTablePublishFailureDetail) {
        guard var glyphs = flowing[band], let i = glyphs.firstIndex(where: { $0.id == glyphID }) else { return }
        glyphs[i].phase = .failed
        glyphs[i].failureReason = detail.shortSummary
        glyphs[i].task = nil
        glyphs[i].failureDetail = detail
        flowing[band] = glyphs
    }

    private func attachTask(_ task: Task<Void, Never>, to glyphID: UUID, in band: UUID) {
        guard var glyphs = flowing[band], let i = glyphs.firstIndex(where: { $0.id == glyphID }) else { return }
        glyphs[i].task = task
        flowing[band] = glyphs
    }

    private func depart(_ glyphID: UUID, in band: UUID) {
        flowing[band]?.removeAll { $0.id == glyphID }
        if flowing[band]?.isEmpty == true { flowing[band] = nil }
        refreshActiveVisualLanes()
    }

    // MARK: The fast Retract — grab a still-drifting (mid-upload) glyph back onto the table

    /// Catch a glyph back onto the table. Behaviour depends on whether it has reached the server:
    ///   - STILL UPLOADING: cancel the in-flight upload (cooperative cancellation aborts the URLSession
    ///     task) — nothing ever lands on the server. Remove the local render.
    ///   - DELIVERED (on the server): drive the durable relay Retract (crypto-shred), keyed by the real
    ///     BlobID + CAS version. (A delivered glyph normally departs after the beat, but a catch in that
    ///     window is honoured as a Retract.)
    ///   - FAILED: it never reached the server; just clear the frozen render.
    func retractFlowing(_ glyph: LightTableFlowingGlyph, from band: UUID) {
        // Snapshot the live row (the passed glyph may be a stale value copy from the view's ForEach).
        let live = flowing[band]?.first(where: { $0.id == glyph.id })
        let phase = live?.phase ?? glyph.phase

        switch phase {
        case .sealing, .uploading, .chasing:
            // All three are still in-flight before the server commits (sealing off-main, uploading bytes, or
            // awaiting the ack mid-await): cancel the publish task — cooperative cancellation aborts it (the
            // detached seal and/or the URLSession upload) before the server commits, so nothing lands.
            live?.task?.cancel()                 // abort the in-flight publish — never reaches the server
            flowing[band]?.removeAll { $0.id == glyph.id }
            refreshActiveVisualLanes()
            flash("Caught it — upload cancelled")
            Haptics.tap()
        case .failed:
            if presentedFailure?.glyphID == glyph.id { presentedFailure = nil }
            flowing[band]?.removeAll { $0.id == glyph.id }
            refreshActiveVisualLanes()
        case .delivered:
            flowing[band]?.removeAll { $0.id == glyph.id }
            refreshActiveVisualLanes()
            guard let blobID = live?.blobID ?? glyph.blobID else { return }
            let version = live?.version ?? glyph.version
            Task {
                do {
                    try await relay.retractStreamBlob(blobID: blobID, expectedVersion: version)
                    flash("Caught it — retracted from \(clickName(band))")
                    Haptics.tap()
                } catch {
                    flash("Too late to catch — Retract it from the Stream's Outbound side")
                    Haptics.cutTear()
                }
            }
        }
    }

    // MARK: Failure presentation + retry (tap the frozen red glyph)

    /// Open the custom failure sheet for a frozen glyph (the red exclamation badge on the streaming line).
    func presentFailure(glyphID: UUID, in band: UUID) {
        guard let glyph = flowing[band]?.first(where: { $0.id == glyphID }),
              glyph.phase == .failed,
              let detail = glyph.failureDetail else { return }
        presentedFailure = detail
    }

    func dismissFailure() {
        presentedFailure = nil
    }

    // MARK: The honest video-length gate (spec: "Publish gate")

    /// Present the first-N-seconds gate for an over-length video, once per frame. Deduped so a multi-Click flick
    /// (each Click's seal independently reports over-cap) raises exactly one sheet. Snapshots the frame's armed,
    /// valid Click targets so "Publish the first N seconds" re-dispatches to the same set with the trim applied.
    private func presentVideoCapGateIfNeeded(frame: LightTableFrame) {
        guard presentedVideoCapGate == nil else { return }
        let targets = streamingClickIDs.filter { !isFamilyClick($0) && armedClicks.contains($0) }
        guard !targets.isEmpty else { return }
        let destination = targets.count == 1 ? clickName(targets[0]) : "\(targets.count) Streams"
        presentedVideoCapGate = VideoCapGate(frameID: frame.id, clickTargets: targets,
                                             destinationName: destination,
                                             capSeconds: Int(StreamDistributionCap.current.maxDurationSeconds.rounded()))
    }

    /// "Publish the first N seconds": trim the DISTRIBUTED copy to the cap and dispatch to the gated frame's
    /// armed Streams. The full clip is untouched (pocket + Apple Photos). Uses the retry completion path
    /// (`maybeCompleteFrameAfterRetry`), so it doesn't collide with the original flick's delivery tally.
    func publishFirstSecondsFromGate(frame: LightTableFrame) {
        guard let gate = presentedVideoCapGate, gate.frameID == frame.id else { return }
        presentedVideoCapGate = nil
        for clickID in gate.clickTargets {
            startTrimmedStreamPublish(frame: frame, into: clickID)
        }
        // A80 — the trimmed copy is still a clip, and `StreamVideoTrimmer` copies its audio through. This is a
        // publish, so it says the same thing the flick does.
        announceSoundIfCarried(frame)
    }

    /// Upgrade CTA — the stub hook for the future bolt-on that lifts the distribution cap (raises both length and
    /// resolution). For now it closes the gate honestly; the full clip stays on the Light Table (and in Photos if
    /// developed). No purchase flow yet — this is the single seam that grows into one.
    func requestVideoCapUpgrade() {
        presentedVideoCapGate = nil
        flash("Full-length sharing is coming soon — your full video stays with you.")
    }

    /// Back out of the gate. The photo stays on the Light Table; nothing was published.
    func dismissVideoCapGate() {
        presentedVideoCapGate = nil
    }

    /// A retry-style trimmed publish (mirrors `retryStreamPublish` but seals the first-N-seconds clip). Kept
    /// separate so the gate re-dispatch reuses the retry completion path rather than the flick tally.
    private func startTrimmedStreamPublish(frame: LightTableFrame, into clickID: UUID) {
        let glyphID = UUID()
        assignVisualLane(for: clickID)
        flowing[clickID, default: []].append(
            LightTableFlowingGlyph(id: glyphID, frameID: frame.id, phase: .sealing, teleporting: false))

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let blob = try await self.relay.publishStreamBlob(
                    capture: self.streamCapture(for: frame, into: clickID, trimToDistributionCap: true),
                    into: clickID,
                    publishBatchID: UUID(),
                    onProgress: { [weak self] p in
                        Task { @MainActor in self?.setProgress(glyphID, in: clickID, to: p) }
                    })
                self.setProgress(glyphID, in: clickID, to: 1)
                self.markDelivered(glyphID, in: clickID, blob: blob)
                self.flash("Published the first \(Int(StreamDistributionCap.current.maxDurationSeconds.rounded()))s → \(self.clickName(clickID))")
                Haptics.keepLanded()
                self.maybeCompleteFrameAfterRetry(frame.id)
                try? await Task.sleep(nanoseconds: UInt64(self.departureBeat * 1_000_000_000))
                self.depart(glyphID, in: clickID)
            } catch is CancellationError {
                self.flowing[clickID]?.removeAll { $0.id == glyphID }
                self.refreshActiveVisualLanes()
            } catch {
                let detail = self.makeFailureDetail(error: error, glyphID: glyphID, band: clickID,
                                                    frameID: frame.id)
                self.markFailed(glyphID, in: clickID, detail: detail)
                self.presentedFailure = detail
                self.flash("Publish to \(self.clickName(clickID)) failed — \(detail.shortSummary)")
                Haptics.cutTear()
            }
        }
        attachTask(task, to: glyphID, in: clickID)
    }

    /// Re-attempt publish for the destination named in `presentedFailure`. The host resolves the frame from
    /// pocket state; if the photo is gone, the sheet closes with no-op.
    func retryPresentedFailure(frame: LightTableFrame) {
        guard let detail = presentedFailure else { return }
        // A9x — and the same boundary here. Deliberately does NOT clear `presentedFailure`: the sheet stays up
        // saying why, rather than dead-ending on a button that silently does nothing.
        guard !isDeveloping(frame) else {
            rejectionPulse &+= 1
            flash("Still developing — this one can go out when it's done")
            Haptics.cutTear()
            return
        }
        presentedFailure = nil
        flowing[detail.bandID]?.removeAll { $0.id == detail.glyphID }
        // AN15 / UI2S-2: re-arm the host's publish handshake before the retry task starts. The original flick
        // inserted the id into the host's `consumingFrameIDs`; the failure evicted it. Without this re-arm the
        // retry's success outcome is dropped by the host guard and the frame is never consumed/shredded.
        onRetryArmed(frame.id)
        // A80 (repair) — AND SAY IT AGAIN HERE. A retry re-dispatches the same sealed bytes with the same audio
        // track, so it is a publish in every sense that matters to the person whose voices are in it. The
        // contract says the line comes up EVERY time such a clip is published; leaving this route out made that
        // sentence false on the one path a photographer reaches by pressing something twice.
        announceSoundIfCarried(frame)
        if detail.isMyPhotos {
            retryMyPhotosSave(frame: frame)
        } else {
            retryStreamPublish(frame: frame, into: detail.bandID)
        }
    }

    private func retryStreamPublish(frame: LightTableFrame, into clickID: UUID) {
        let glyphID = UUID()
        assignVisualLane(for: clickID)
        flowing[clickID, default: []].append(
            LightTableFlowingGlyph(id: glyphID, frameID: frame.id, phase: .sealing, teleporting: false))

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let blob = try await self.relay.publishStreamBlob(
                    capture: self.streamCapture(for: frame, into: clickID),
                    into: clickID,
                    publishBatchID: UUID(),
                    onProgress: { [weak self] p in
                        Task { @MainActor in self?.setProgress(glyphID, in: clickID, to: p) }
                    })
                self.setProgress(glyphID, in: clickID, to: 1)
                self.markDelivered(glyphID, in: clickID, blob: blob)
                self.flash("Published → \(self.clickName(clickID))")
                Haptics.keepLanded()
                self.maybeCompleteFrameAfterRetry(frame.id)
                try? await Task.sleep(nanoseconds: UInt64(self.departureBeat * 1_000_000_000))
                self.depart(glyphID, in: clickID)
            } catch is CancellationError {
                self.flowing[clickID]?.removeAll { $0.id == glyphID }
            } catch {
                let detail = self.makeFailureDetail(error: error, glyphID: glyphID, band: clickID,
                                                    frameID: frame.id)
                self.markFailed(glyphID, in: clickID, detail: detail)
                self.presentedFailure = detail
                self.flash("Publish to \(self.clickName(clickID)) failed — \(detail.shortSummary)")
                Haptics.cutTear()
            }
        }
        attachTask(task, to: glyphID, in: clickID)
    }

    private func retryMyPhotosSave(frame: LightTableFrame) {
        let band = myPhotosID
        let glyphID = UUID()
        assignVisualLane(for: band)
        flowing[band, default: []].append(
            LightTableFlowingGlyph(id: glyphID, frameID: frame.id, phase: .sealing, teleporting: false))

        let task = Task { [weak self] in
            guard let self else { return }
            let saveResult = Task { await self.saveToMyPhotos(frame.id) }

            try? await Task.sleep(nanoseconds: UInt64(self.myPhotosPrepDuration * 1_000_000_000))
            if Task.isCancelled { return }

            self.beginSimFill(glyphID, in: band)
            let steps = 60
            let perStep = self.myPhotosSimDuration / Double(steps)
            for s in 1...steps {
                if Task.isCancelled { return }
                try? await Task.sleep(nanoseconds: UInt64(perStep * 1_000_000_000))
                self.setSimProgress(glyphID, in: band, to: Double(s) / Double(steps))
            }

            let ok = await saveResult.value
            if ok {
                self.setSimProgress(glyphID, in: band, to: 1)
                self.beginAck(glyphID, in: band)
                self.flash("Saved to My Photos")
                Haptics.keepLanded()
                self.maybeCompleteFrameAfterRetry(frame.id)
                try? await Task.sleep(nanoseconds: UInt64(self.myPhotosAckDuration * 1_000_000_000))
                self.markDelivered(glyphID, in: band, blob: nil)
                try? await Task.sleep(nanoseconds: 300_000_000)
                self.depart(glyphID, in: band)
            } else {
                let detail = self.makeFailureDetail(error: nil, glyphID: glyphID, band: band, frameID: frame.id,
                                                    myPhotosSaveFailed: true)
                self.markFailed(glyphID, in: band, detail: detail)
                self.presentedFailure = detail
                self.flash("Couldn't save to My Photos — nothing was written.")
                Haptics.cutTear()
            }
        }
        attachTask(task, to: glyphID, in: band)
    }

    /// After a successful retry, consume the frame only when every destination for that photo has finished
    /// (no frozen failures and no in-flight glyphs remain for the same frame id).
    private func maybeCompleteFrameAfterRetry(_ frameID: UUID) {
        let glyphs = flowing.values.flatMap { $0 }.filter { $0.frameID == frameID }
        let stillFailed = glyphs.contains { $0.phase == .failed }
        let stillInFlight = glyphs.contains {
            $0.phase == .sealing || $0.phase == .uploading || $0.phase == .chasing
        }
        guard !stillFailed, !stillInFlight else { return }
        onPublishOutcome(frameID, true)
    }

    private func makeFailureDetail(error: Error?,
                                 glyphID: UUID,
                                 band: UUID,
                                 frameID: UUID,
                                 myPhotosSaveFailed: Bool = false) -> LightTablePublishFailureDetail {
        let isPhotos = isMyPhotos(band)
        let destination = isPhotos ? "My Photos" : clickName(band)
        let presentation = Self.failurePresentation(for: error,
                                                    destination: destination,
                                                    isMyPhotos: isPhotos,
                                                    clickID: isPhotos ? nil : band,
                                                    myPhotosSaveFailed: myPhotosSaveFailed)
        return LightTablePublishFailureDetail(glyphID: glyphID,
                                              frameID: frameID,
                                              bandID: band,
                                              destinationName: destination,
                                              isMyPhotos: isPhotos,
                                              title: presentation.title,
                                              message: presentation.message,
                                              technicalDetail: presentation.technicalDetail,
                                              shortSummary: presentation.shortSummary)
    }

    /// Maps publish errors to plain-English copy for the failure sheet (and the flash banner's short line).
    ///
    /// `clickRows` is the account's live `list_my_clicks` set, used ONLY by the `.forbidden` arm to name the real
    /// per-Click cause. It defaults to nil, which reads `ClickNameCache.shared` — the production source. It is a
    /// parameter at all so the refusal copy can be asserted without seeding a process-wide singleton from a test.
    static func failurePresentation(for error: Error?,
                                    destination: String,
                                    isMyPhotos: Bool,
                                    clickID: UUID? = nil,
                                    myPhotosSaveFailed: Bool = false,
                                    clickRows: [MyClickRow]? = nil)
    -> (title: String, message: String, technicalDetail: String?, shortSummary: String) {
        if myPhotosSaveFailed {
            return (title: "Couldn't save to My Photos",
                    message: "myClick couldn't write this photo to Apple Photos. Nothing was saved — your original is still on the Light Table.",
                    technicalDetail: nil,
                    shortSummary: "nothing was written")
        }

        let resolved = error.map { unwrapPublishError($0) } ?? error
        // A9x — THE LEAK BOUNDARY refusal, before the URLError block so the Click path never prints a raw enum
        // through the "Publish to X failed — <summary>" line.
        if let storeError = resolved as? StoreError, case .renderCatchUpInFlight = storeError {
            return (title: "Still developing",
                    message: "myClick is redrawing this clip because the rule about which faces stay clear was tightened. It can go out once the new version has landed — what is on the phone right now is the older picture.",
                    technicalDetail: nil,
                    shortSummary: "still developing")
        }
        if let urlError = resolved as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return (title: "No connection",
                        message: "You're offline or in Airplane Mode, so this photo couldn't reach \(destination). Connect to the internet, then try again.",
                        technicalDetail: urlError.localizedDescription,
                        shortSummary: "no connection")
            case .timedOut:
                return (title: "Connection timed out",
                        message: "The upload to \(destination) took too long. Check your connection and try again.",
                        technicalDetail: urlError.localizedDescription,
                        shortSummary: "timed out")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return (title: "Can't reach the server",
                        message: "Your phone couldn't reach myClick's servers to publish to \(destination). Check your connection and try again.",
                        technicalDetail: urlError.localizedDescription,
                        shortSummary: "can't reach server")
            default:
                break
            }
        }

        if let relay = resolved as? StreamRelayError {
            switch relay {
            case .staleGroupKeyVersion:
                return (title: "Click key out of date",
                        message: "This Click's encryption key changed while you were publishing. Open My Clicks to refresh, then try again.",
                        technicalDetail: nil,
                        shortSummary: "group key out of date")
            case .groupKeyUnavailable:
                return (title: "Couldn't get this Click's key",
                        message: "myClick couldn't unlock the encryption key for \(destination). Make sure you're still a member, then try again.",
                        technicalDetail: nil,
                        shortSummary: "couldn't get this Click's key")
            // C29: MEMBERSHIP ONLY. This used to read "You're no longer a photographer for X" while the title
            // said "Not a member" — two different causes in one card, and the wrong one shown to a user who is
            // still very much a member and has only lost `can_capture`. That case now classifies as
            // `.forbidden` (see `SupabaseStreamRelayApiClient.classifyPublishError`), which resolves the honest
            // per-Click cause below. What is left here is the genuine article: no valid session, or no active
            // membership at all. Say that and nothing else.
            case .notAMember:
                return (title: "Not a member",
                        message: "You're not an active member of \(destination), so this photo can't be published there.",
                        technicalDetail: nil,
                        shortSummary: "not a member")
            case .licenceLapsed:
                // The honest sentence for the ONE screen where this person would otherwise pay us. It says
                // three things on purpose: what ran out, what still works (the camera and its blurring —
                // money stops sending, never seeing), and what the two seats actually buy, because a
                // streaming seat is the thing a sponsored parent already holds and it does NOT restore
                // sending. Before this arm existed a lapsed trial fell through to `.notAMember` and told
                // them they were "no longer a photographer", which was simply untrue.
                //
                // DELIBERATELY DOES NOT NAME THE LENGTH OF THE TRIAL. It used to open "The 30 days you got
                // at signup are up", which put a second copy of that number in the app while the only real
                // one lives in `_signup_trial_window()` on the server — the function that actually decides
                // when this refusal fires. Two copies of one number is how they come to disagree, and the
                // copy on the phone is the one that ships in a build nobody can hot-fix. The server's own
                // sentence names no number either ("the free trial you got at signup has ended"); this now
                // matches it.
                return (title: "Your free trial has ended",
                        message: "The free trial you got at signup has ended, so myClick can't send this photo to \(destination). Your camera still works and still blurs strangers — this only stops photos leaving the phone. A photographer seat turns sending back on; a streaming seat only lets you receive.",
                        technicalDetail: nil,
                        shortSummary: "free trial has ended")
            case .streamingDisabled:
                return (title: "Streaming is off",
                        message: "Streaming is turned off for \(destination). Turn it on in My Clicks, then try again.",
                        technicalDetail: nil,
                        shortSummary: "streaming is off for this Click")
            // THE SERVER REFUSED, and the cause is resolved per Click on-device. Two paths land here, and
            // since C29 they agree: `authorize_stream_upload` folds `can_capture = false` and
            // `streaming_enabled = false` into one boolean the edge fn turns into a 403 (this is the branch a
            // revoked photographer normally hits — the upload slot is requested BEFORE the publish RPC on the
            // real byte path), and `publish_stream_blob`'s own can_capture / streaming-off raises now classify
            // here too rather than as `.notAMember`. `ClickNameCache` holds the account's live `list_my_clicks`
            // rows, so it can name the real reason. A stale or missing row falls through to the generic
            // "Not allowed" — vague, but never a false claim about the user's membership.
            //
            // A LAPSED LICENCE NO LONGER LANDS HERE. Both gates now raise the stable `licence_lapsed` token
            // and both clients read it, so that case reaches `.licenceLapsed` above and gets its own honest
            // sentence. It used to arrive as this generic "not allowed", which is the vague-but-not-false
            // surface — and on that one case it WAS false by implication, because nothing about the user's
            // permissions had changed.
            case .forbidden:
                let rows = clickRows ?? ClickNameCache.shared.rows
                if let id = clickID, let row = rows.first(where: { $0.clickID == id }) {
                    if !row.streamingEnabled {
                        return (title: "Streaming is off",
                                message: "Streaming is turned off for \(destination). Turn it on in My Clicks, then try again.",
                                technicalDetail: nil,
                                shortSummary: "streaming is off for this Click")
                    }
                    // A77 — DRAW THE DISTINCTION, and draw it in the product's own word. This copy used to read
                    // "Not authorized to capture" / "You're not a capture-authorized member of X", which got both
                    // halves wrong at once: `can_capture` is the INTERNAL field name and the house rule is
                    // PHOTOGRAPHER in user copy, never capture/capturer; and "not a member" is the one claim this
                    // message exists to AVOID — they ARE a member, which is exactly why the refusal needs saying.
                    // Carl's wording (2026-08-08): name the membership first, then the missing right.
                    //
                    // Calm, not alarming, on purpose: the publish picker already filters to Clicks the account
                    // holds photographer rights in (`validBands`), so this fires mainly on a stale roster row or
                    // a revoke that raced the flick — not on something the user did wrong.
                    if !row.canCapture {
                        return (title: "Not a photographer here",
                                message: "You're in \(destination), but you're not one of its photographers — so photos can't go there from you.",
                                technicalDetail: nil,
                                shortSummary: "not one of this Click's photographers")
                    }
                }
                return (title: "Not allowed",
                        message: "You're not allowed to publish to \(destination) right now.",
                        technicalDetail: nil,
                        shortSummary: "not allowed to publish here")
            case .nothingToPublish:
                return (title: "Nothing to publish",
                        message: "This photo has no valid context to publish to \(destination).",
                        technicalDetail: nil,
                        shortSummary: "nothing to publish")
            case .cannotDecrypt:
                return (title: "Couldn't seal this photo",
                        message: "myClick couldn't prepare the obscured copy for \(destination). Your photo is still on the Light Table.",
                        technicalDetail: nil,
                        shortSummary: "couldn't seal this photo")
            case .noEntitlement:
                return (title: "Streaming isn't active",
                        message: "Your subscription for \(destination) isn't active, so this photo can't be published there right now.",
                        technicalDetail: nil,
                        shortSummary: "streaming isn't active")
            case .malformedResponse:
                return (title: "Unexpected server response",
                        message: "The server sent something myClick didn't expect while publishing to \(destination). Try again in a moment.",
                        technicalDetail: nil,
                        shortSummary: "unexpected server response")
            case .videoOverDistributionCap:
                // The honest video-length reason. Normally the gate intercepts this BEFORE any glyph freezes;
                // this copy only shows in the rare case it surfaces as a failure. Never the fake "upload didn't
                // finish / Retry" — a Retry could never succeed on an over-length clip.
                return (title: "Longer than a Stream allows",
                        message: "This clip is longer than a Stream can carry. Your full video stays with you — publish the first few seconds to share it to \(destination).",
                        technicalDetail: nil,
                        shortSummary: "longer than a Stream allows")
            // `.retiredWorld` is a RECEIVE-side classification (a viewer opening a pre-reset blob); it cannot
            // arise on this publish/send path, but it is folded into the generic "couldn't publish" copy for
            // switch-exhaustiveness rather than given publish-specific wording that would never show.
            case .notLive, .distributionRevoked, .scopeMismatch, .scopeNotPermitted,
                 .versionConflict, .retiredWorld:
                return (title: isMyPhotos ? "Couldn't save" : "Couldn't publish",
                        message: isMyPhotos
                            ? "myClick couldn't save this photo to Apple Photos. Nothing was written."
                            : "The upload to \(destination) didn't finish. Your photo is still on the Light Table.",
                        technicalDetail: String(describing: relay),
                        shortSummary: "upload didn't finish")
            }
        }

        // A video that can't be shared as-is (an unfinished render, or a clip still over the byte cap after
        // trimming). HONEST — never "the upload didn't finish", which would be a lie: nothing was wrong with the
        // connection. The full video is safe; only the shareable copy was refused.
        if let store = resolved as? StoreError, case .streamVideoPublicationBlocked = store {
            return (title: isMyPhotos ? "Couldn't save" : "Can't share this video",
                    message: isMyPhotos
                        ? "myClick couldn't save this video to Apple Photos. Nothing was written."
                        : "myClick couldn't prepare this video to share to \(destination). Your full video is safe on the Light Table.",
                    technicalDetail: String(describing: store),
                    shortSummary: "can't share this video")
        }

        // A LIVE PHOTO whose pair can't be shared as-is. Live sharing now works — so this is NEVER a blanket
        // "Live Photos can't be shared" (that would be false), NEVER the video copy above (nothing is wrong with
        // the video), and NEVER "the upload didn't finish" (nothing was on the wire). Two honest, Live-specific
        // reasons: one half of the pair is missing (an incomplete Live), or the photo + motion together are
        // larger than a Stream can carry. Either way the original Live Photo is untouched on the Light Table.
        if let store = resolved as? StoreError {
            switch store {
            case .streamLiveAggregateIncomplete:
                return (title: isMyPhotos ? "Couldn't save" : "Can't share this Live Photo",
                        message: isMyPhotos
                            ? "myClick couldn't save this Live Photo to Apple Photos. Nothing was written."
                            : "This Live Photo is missing part of its pair, so myClick can't share it to \(destination). Your Live Photo is safe on the Light Table.",
                        technicalDetail: String(describing: store),
                        shortSummary: "can't share this Live Photo")
            case .streamLiveAggregateOverBudget:
                return (title: isMyPhotos ? "Couldn't save" : "This Live Photo is too big to share",
                        message: isMyPhotos
                            ? "myClick couldn't save this Live Photo to Apple Photos. Nothing was written."
                            : "This Live Photo's photo and motion together are larger than a Stream can carry, so it can't be shared to \(destination). Your Live Photo is safe on the Light Table.",
                        technicalDetail: String(describing: store),
                        shortSummary: "Live Photo too big to share")
            default:
                break
            }
        }

        let fallbackMessage = isMyPhotos
            ? "myClick couldn't save this photo to Apple Photos. Nothing was written."
            : "The upload to \(destination) didn't finish. Your photo is still on the Light Table."
        let technical = resolved.map { String(describing: $0) }
        return (title: isMyPhotos ? "Couldn't save to My Photos" : "Couldn't publish",
                message: fallbackMessage,
                technicalDetail: technical,
                shortSummary: "upload didn't finish")
    }

    private static func unwrapPublishError(_ error: Error) -> Error {
        if error is URLError || error is StreamRelayError { return error }
        let ns = error as NSError
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return unwrapPublishError(underlying)
        }
        return error
    }

    func flash(_ text: String) {
        status = text
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            await MainActor.run { self?.status = nil }
        }
    }
}

// MARK: - LightTablePublishBand — one destination band (a contributing Click, or My Photos)

struct LightTablePublishBand: Identifiable, Equatable {
    let id: UUID
    let name: String
    let isMyPhotos: Bool
    /// Sticky-armed for this photo (INV-1) — the SOUTH-flick publish target.
    let armed: Bool
    /// This photo has at least one recognised face for this Click (drives the green-candidate state, INV-2,
    /// and the faces-in-this-photo reorder of non-live streams).
    let hasFaces: Bool
    /// False when this Click's streaming is off — the band is visible but not armable (LT-3).
    var streamingEnabled: Bool = true
}

// MARK: - LightTablePublishFailureDetail — the tap-to-open failure sheet for a frozen publish glyph

struct LightTablePublishFailureDetail: Identifiable, Equatable {
    let glyphID: UUID
    let frameID: UUID
    let bandID: UUID
    let destinationName: String
    let isMyPhotos: Bool
    let title: String
    let message: String
    /// Optional technical detail (e.g. URLError text) for the curious; never the only explanation.
    let technicalDetail: String?
    /// One-line summary for the transient flash banner.
    let shortSummary: String

    var id: UUID { glyphID }
}

// MARK: - VideoCapGate — the honest "publish the first N seconds" sheet for an over-length clip

/// Presented BEFORE publishing when a clip is longer than the §11.2.1 distribution cap. Carries what the sheet
/// needs to be honest and to act: which frame, which armed Streams to trim-and-send, and the cap length for the
/// copy. Reassuring, not a failure — the full clip is never touched.
struct VideoCapGate: Identifiable, Equatable {
    /// The over-length video frame awaiting the user's choice (one gate per frame).
    let frameID: UUID
    /// The armed, valid Click streams to publish the first-N-seconds trim into on confirm.
    let clickTargets: [UUID]
    /// A short destination label for the copy (a single Click's name, or "N Streams").
    let destinationName: String
    /// The distribution cap length in whole seconds, read from `StreamDistributionCap` so the copy and the
    /// countdown never disagree.
    let capSeconds: Int

    var id: UUID { frameID }
}

// MARK: - LightTableFlowingGlyph — a published copy drifting across its band as it UPLOADS (the flowing river)
//
// The horizontal position across the band = REAL upload progress (INV-4), NOT a retention timer. The glyph
// starts at the upstream (left) edge and travels right as bytes upload; the photo's own border traces
// clockwise with the SAME value. PHASE FLOW for a STREAM publish (build 897): `.sealing` (INDETERMINATE — the
// off-main decrypt + shared-copy build + AES seal runs; the glyph chases the SAME comet as `.chasing` so it is
// NEVER static while sealing) → `.uploading` (DETERMINATE fill on the first real upload byte) → `.chasing`
// (all bytes sent, AWAITING the server ack — full border + lapping comet so the send→confirm gap never reads
// as STUCK) → `.delivered` (server confirmed; departs after the beat) OR `.failed` (frozen + error badge —
// never slides off). So: indeterminate work CHASES, measurable bytes FILL. The glyph holds its publish `Task`
// through `.sealing`/`.uploading`/`.chasing` so a catch can cancel at any point before the server commits.
// (The My Photos LOCAL save runs a SIMULATED schedule, build 911; K23: spawns `.sealing` for a 0.5s PREP chase →
//  `.uploading` 1.5s determinate fill → `.chasing` 0.5s ACK → `.delivered` depart; no relay seal/ack — the local
//  save IS the completion, awaited in parallel to gate departure.)
struct LightTableFlowingGlyph: Identifiable, Equatable {
    enum Phase: Equatable { case sealing, uploading, chasing, delivered, failed }

    let id: UUID            // a local render handle (the server BlobID lands in `blobID` on delivery)
    let frameID: UUID
    /// 0 at the upstream head → 1 at the downstream edge. Driven by real bytes-on-the-wire; monotone.
    var progress: Double = 0
    var phase: Phase = .uploading
    /// The relay BlobID, present once the server confirms receipt — the durable Retract handle.
    var blobID: UUID? = nil
    /// The CAS version to echo on a Retract (`StreamBlob.version`).
    var version: Int = 0
    /// Build 898: TRUE while the TELEPORT entry animation is running. The teleport overlay draws the glyph
    /// (reconstituting bottom-up at the lane middle); the lane's normal traveler render SKIPS it until the
    /// teleport completes, at which point this flips false and the glyph appears AT THE LANE MIDDLE and picks
    /// up the live 897 phase (sealing/uploading/chasing/…) in place. The relay/seal Task started at the flick,
    /// so by teleport's end the live phase is already correct — the teleport never restarts the seal.
    var teleporting: Bool = false
    /// Build 1115: the honest, plain-English reason a `.failed` glyph froze. Set by `markFailed` from the
    /// publish path's failure (a stream relay error → `describe(error)`; a My Photos save failure → a fixed
    /// "nothing was written" line). Carried on the glyph so the rack's tap-on-red-icon popup can surface WHAT
    /// failed, not just THAT it failed. Build 1116: the popup is now the SINGLE durable failure surface — the
    /// transient `flash(...)` banner no longer fires for the failed case (avoid double-signalling the same
    /// failure). The frozen glyph stays until caught/retracted, so this is the durable source the popup reads.
    /// nil unless `.failed`.
    var failureReason: String? = nil
    /// The in-flight publish task (present through `.sealing`/`.uploading`/`.chasing`) so a catch can abort
    /// before the server commits; cleared by `markDelivered`/`markFailed`. Excluded
    /// from `Equatable` (a `Task` isn't `Equatable`; identity + phase + progress define UI equality).
    var task: Task<Void, Never>? = nil
    /// Plain-English failure copy for the tap-to-open sheet; present only while `.failed`.
    var failureDetail: LightTablePublishFailureDetail? = nil

    static func == (lhs: LightTableFlowingGlyph, rhs: LightTableFlowingGlyph) -> Bool {
        lhs.id == rhs.id && lhs.frameID == rhs.frameID && lhs.progress == rhs.progress
            && lhs.phase == rhs.phase && lhs.blobID == rhs.blobID && lhs.version == rhs.version
            && lhs.teleporting == rhs.teleporting && lhs.failureDetail == rhs.failureDetail
            && lhs.failureReason == rhs.failureReason
    }
}

// MARK: - LightTableTeleport — the build-898 publish "teleporter" drive state (one active at a time)
//
// A downward armed flick CONSUMES the photo into the teleporter: the flicked photo DRAINS bottom-up while a
// vertical converging Matrix channel funnels it down into each armed lane's MIDDLE, where the destination glyph
// RECONSTITUTES bottom-up in LOCK STEP (photo-drained-fraction == glyph-rebuilt-fraction == `p`). One `p:0→1`
// over `teleportDuration` drives BOTH fronts. The glyphs already exist (spawned `teleporting=true` at the
// flick, their relay/seal Tasks already running); at `p==1` they flip to non-teleporting and take over in their
// lanes. The view reads `frameID` (for the draining thumbnail) + `targetBandIDs` (which lanes reconstitute).
struct LightTableTeleport: Equatable {
    let id: UUID
    let frameID: UUID
    /// The armed destination lanes the photo teleports INTO (Click lanes + optionally My Photos).
    let targetBandIDs: [UUID]
    /// Build 901: the wall-clock start (CFAbsoluteTime) + the duration. The overlay computes `p` LIVE off the
    /// `TimelineView(.animation)` clock as `clamp((now - startedAt)/duration, 0, 1)` INSIDE the Canvas closure
    /// — the SIM proved the drain + reconstitution were FROZEN (p read once in the outer `body` scope didn't
    /// track per-frame). This is the single source of truth, animating every frame; the model still fires
    /// `finishTeleport` at the end.
    let startedAt: TimeInterval
    let duration: TimeInterval
    /// Build 908: the FROZEN on-screen rect of the flicked photo (in the host's `teleportSpace`). Normally nil —
    /// the flicked frame stays in the strip (slot held) and the drain reads the LIVE cell rect; this frozen rect
    /// is only the fallback for a teleport entry that passed no live cell.
    let frozenPhotoRect: CGRect?
    /// Vestigial model-side mirror (kept for source compatibility); the overlay drives `p` off the clock now.
    var p: Double = 0
}
