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
//   - Bands are the CURRENT photo's contributing Clicks (`LightTableFrame.contributingClickIDs`, the
//     ADR-0014 provenance set) + a synthetic My Photos band.
//   - ARMING IS STICKY ACROSS PHOTOS (INV-1). A freshly-centred photo arms NOTHING by itself; humans
//     publish in BATCHES, so an armed Click ("Class 3B") stays armed as the user pages to the next photo.
//     The armed set is keyed by Click IDENTITY, never reset per frame. Disarming is sticky too: once a band
//     is turned off it stays off until the user manually re-arms it. `setCurrentFrame` ONLY tracks which
//     frame is centred (for coverage display + flick validity) — it NEVER re-derives `armed`.
//   - A band is a valid target for THIS photo only if it is one of the photo's contributing Clicks (or My
//     Photos). A sticky-armed Click that is not contributing the current photo simply isn't shown / isn't a
//     target for that photo, but stays armed for the photos where it IS contributing.
//   - RED / GREEN states (INV-2, functional colour, approved): a RED band label = armed but this photo has
//     ZERO recognised faces for that Click — ADVISORY ONLY, it STILL PUBLISHES (a scenery shot with no kids
//     must still stream). A GREEN band label = a CANDIDATE: not armed, but this photo HAS faces for it; it
//     floats UP directly below the armed bands. Band order: armed (stable), then green candidates, then the
//     rest, then My Photos.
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
    /// The My Photos save — the leak boundary. The host wires this to `session.develop(using:)` (or the
    /// per-frame saver), so the My Photos band inherits the table's existing irreversible-write gate; the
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
    /// First-publish blast-radius copy: id -> subscriber count, for the one-time confirm. Empty until the
    /// real subscriber count lands; absent ids fall back to a generic "Published →" note.
    private let blastRadius: [UUID: Int]
    /// The ASYNC per-Click read of per-CHILD distribution consent (keyed by SERVER person id → `distribute`).
    /// `coverage(of:in:)` is SYNC and runs in hot render paths, but this read is async, so the model CACHES
    /// the result per Click (`distributeCache`) and refreshes it off `setCurrentFrame`; `coverage()` only ever
    /// reads the cache. FAIL-CLOSED: the read returns an EMPTY map on any error and a Click absent from the
    /// cache counts ZERO coverage, so an unread/failed Click can only ever UNDER-count (never over-count a
    /// sharing-off child as clear). The SAME closure backs the seal path, so the chip and the pixels agree.
    private let distributeByClick: (UUID) async -> [UUID: Bool]

    /// Build 901: per-flicked-frame delivery tally — how many armed destinations are still outstanding, and
    /// whether any has already failed/cancelled. When `remaining` hits 0 the aggregate outcome fires
    /// `onPublishOutcome` exactly once. Keyed by frame id (a multi-arm flick shares one tally).
    private struct DeliveryTally { var remaining: Int; var anyFailed: Bool }
    private var deliveryTallies: [UUID: DeliveryTally] = [:]

    // MARK: Published state

    /// The current frame the rack is centred on. Set by the host as the loupe/strip pages. Used ONLY for
    /// coverage display + flick validity — NEVER to re-derive `armedClicks` (the sticky-arming guard).
    @Published private(set) var currentFrameID: UUID?

    /// The STICKY armed Click ids (or the My Photos pseudo-id). Keyed by identity, inherited across paging
    /// (INV-1). A Click stays here until the user manually disarms it; disarm is sticky too.
    @Published private(set) var armedClicks: Set<UUID> = []

    /// ADR-0028: the PINNED stream ids. Pin governs POSITION + VISIBILITY in the selection — a pinned stream
    /// HOLDS its slot (it does not reorder as you page between photos) and is always reachable. Distinct from
    /// `armedClicks` (which governs whether a flick PUBLISHES to it): a stream can be pinned-but-not-armed
    /// (always visible, not a target) or armed-but-not-pinned (a target that still floats by relevance).
    /// Apple Photos is pinned BY DEFAULT through this SAME set (not a special-cased slot) and is UNPINNABLE —
    /// `togglePin` refuses to remove it, so it always holds its position. Seeded with `myPhotosID` so My Photos
    /// ships pinned with no parallel code path. Keyed by identity, inherited across paging like `armedClicks`.
    @Published private(set) var pinnedClicks: Set<UUID> = [LightTablePublishModel.myPhotosID]

    /// The flowing-river glyphs per band id (a freshly published copy drifting downstream as it uploads).
    @Published private(set) var flowing: [UUID: [LightTableFlowingGlyph]] = [:]

    /// A transient fail-loud / confirmation caption (the view shows it as a banner, then it auto-clears).
    @Published var status: String?

    /// A one-shot bump on a rejected flick (nothing armed-and-valid), so the view can pulse the bands once.
    @Published private(set) var rejectionPulse: Int = 0

    /// Build 898: the ACTIVE teleport drive (nil when no publish is teleporting in). The rack's teleport
    /// overlay reads its `p` (lock-sync drain/rebuild) + `frameID` + `targetBandIDs`. One at a time: a new
    /// armed flick replaces it (its own glyphs are freshly spawned `teleporting`).
    @Published private(set) var teleport: LightTableTeleport?

    /// The CACHED per-Click distribute map (`clickID → [personID: distribute]`), refreshed off
    /// `setCurrentFrame` from the async `distributeByClick` read. `coverage()` reads ONLY this cache (it is
    /// sync + on the hot path). FAIL-CLOSED: a Click absent here, or a person absent from a Click's inner map,
    /// or a person whose flag is not an explicit `true`, is NOT counted as clear coverage — so an unread /
    /// failed read can only under-count, never present a sharing-off child as clear. Published so the bands
    /// re-render the moment the read lands.
    @Published private(set) var distributeCache: [UUID: [UUID: Bool]] = [:]
    /// The in-flight distribute refresh, cancelled + replaced when the centred frame changes so a stale read
    /// never clobbers a newer one.
    private var distributeRefreshTask: Task<Void, Never>?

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
    private let departureBeat: TimeInterval = 0.45 * LightTablePublishModel.publishSlowmo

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
    /// That shape runs AFTER the ~1s teleport entry (which is the SEPARATE drain/reconstitution, unchanged):
    /// teleport(~1s) → 1s PREP (`myPhotosPrepDuration`, a chase beat) → 3s TRAVEL (this fill) → 1s ACK
    /// (`myPhotosAckDuration`, a chase/hold) → depart. APPLE-PHOTOS ONLY; the Click STREAM lanes keep their
    /// REAL byte-driven timing (untouched). (Build 903: ×`publishSlowmo` for slow-mo — base value is 3.)
    private let myPhotosSimDuration: TimeInterval = 3 * LightTablePublishModel.publishSlowmo

    /// Build 911: the Apple Photos lane's PREP beat (seconds) — a distinct "preparing" hold that runs IN-LANE
    /// AFTER the teleport reconstitution and BEFORE the determinate fill begins. Mirrors the stream lanes'
    /// `.sealing` phase: the glyph chases the comet (indeterminate) for this beat so the fill doesn't start the
    /// instant the teleport lands. APPLE-PHOTOS ONLY (streams seal for real, off-main). The opening beat of the
    /// in-lane 1s PREP + 3s TRAVEL + 1s ACK shape. (×`publishSlowmo` so slow-mo scales it — base value is 1.0.)
    private let myPhotosPrepDuration: TimeInterval = 1.0 * LightTablePublishModel.publishSlowmo

    /// Build 911: the Apple Photos lane's ACK beat (seconds) — a confirmation/hold AFTER the fill completes and
    /// BEFORE departure, the closing beat of the in-lane 1s PREP + 3s TRAVEL + 1s ACK shape. Mirrors the
    /// streams' `.chasing` (awaiting-ack) phase: full border + lapping comet. APPLE-PHOTOS ONLY: the Click
    /// STREAM lanes keep their shorter shared `departureBeat` (real-ack flow). The depart still GATES on the
    /// REAL `saveToMyPhotos` outcome — on a save FAILURE the glyph freezes + error badge (fail-loud), no ack/
    /// depart. (×`publishSlowmo` like the others, so a future slow-mo scales it too — base value is 1.0.)
    private let myPhotosAckDuration: TimeInterval = 1.0 * LightTablePublishModel.publishSlowmo

    /// Build 898: the publish TELEPORT ENTRY duration (seconds) — the SHARED drain + converging channel +
    /// bottom-up reconstitution for ALL lanes, run off one `p:0→1` over this window, after which the glyph hands
    /// off to the live phase machine at the lane middle. This is the ENTRY animation ONLY; the Apple Photos
    /// in-lane 1s prep + 3s travel + 1s ack (build 911) runs AFTER this and is independent of it. Build 901:
    /// 1.3s → 1.0s. Build 911: 1.0s → 0.5s (halve the teleport — snappier drain/reconstitute everywhere; Carl).
    /// (The relay/seal Task runs in parallel, so by the time this ends the seal may be done + bytes flowing.)
    /// (Build 903: ×`publishSlowmo` for the temporary screenshot slow-mo — base value is 0.5. This flows into
    /// `teleport.duration`, so it slows BOTH the drain AND the bottom-up reconstitution `p`.)
    private let teleportDuration: TimeInterval = 0.5 * LightTablePublishModel.publishSlowmo

    /// Clicks already shown their one-time first-publish blast-radius confirm this session.
    private var confirmedClicks: Set<UUID> = []

    private var flashTask: Task<Void, Never>?

    /// Build 898: the running teleport drive (the `p:0→1` ticker). Cancelled + replaced when a new armed flick
    /// teleports in, so two flicks never fight over `teleport`.
    private var teleportTask: Task<Void, Never>?

    init(relay: StreamRelayApiClient,
         clickName: @escaping (UUID) -> String,
         isFamilyClick: @escaping (UUID) -> Bool = { _ in false },
         saveToMyPhotos: @escaping (UUID) async -> Bool,
         onPublishOutcome: @escaping (_ frameID: UUID, _ success: Bool) -> Void = { _, _ in },
         onTeleportEnd: @escaping (_ frameID: UUID) -> Void = { _ in },
         blastRadius: [UUID: Int] = [:],
         distributeByClick: @escaping (UUID) async -> [UUID: Bool] = { _ in [:] }) {
        self.relay = relay
        self.clickName = clickName
        self.isFamilyClick = isFamilyClick
        self.saveToMyPhotos = saveToMyPhotos
        self.onPublishOutcome = onPublishOutcome
        self.onTeleportEnd = onTeleportEnd
        self.blastRadius = blastRadius
        self.distributeByClick = distributeByClick
    }

    // MARK: Current photo + valid bands (ordered: armed, green candidates, rest, My Photos)

    /// The valid destination streams for `frame`, ORDERED per ADR-0028: PINNED streams first (they HOLD their
    /// position, stable in their canonical order — the contributing Clicks in contributing order, then Apple
    /// Photos last in the pinned group so it stays anchored at the seam), then the UNPINNED streams reordered
    /// by faces-in-this-photo (green candidates — those whose people appear in this photo — float toward the
    /// front so the relevant destinations are nearest the thumb), then the remaining unpinned streams. Each
    /// band carries its own `armed` / `hasFaces` / `pinned` so the selection view draws + colours it.
    ///
    /// PIN vs ARM are orthogonal here: the ORDER is governed by pin (pinned hold, unpinned reorder by faces);
    /// the COLOUR + publish-target is governed by arm + faces (unchanged from INV-2). Apple Photos is just a
    /// pinned stream (it ships in `pinnedClicks`), so it falls out of this ordering naturally — no special
    /// append, no parallel branch.
    func validBands(for frame: LightTableFrame?) -> [LightTablePublishBand] {
        guard let frame else { return [myPhotosBand] }
        // #480 (corrected, build 892): drop ONLY the FAMILY Click — the SAME signal the Clicks list uses to
        // hide My Family. A peer/school Click ALWAYS shows, even single-member.
        // F9b drop-the-band (build 1115, H3 accepted): a photo's frozen `contributingClickIDs`
        // (ADR-0014, set at capture) can include a Click the user has since left or been removed
        // from. That Click is NOT in current membership (`ClickNameCache.shared.rows`, sourced from
        // `list_my_clicks`), so its name can't resolve and the band would fall back to a raw 8-char
        // UUID prefix. Fail-closed: DROP the band for that Click — the photo still develops to
        // Apple Photos and to the Clicks the user still belongs to. The long-term proper fix is
        // ADR 0032's tombstone store (a left Click's name should still resolve for historical
        // context); this is the short-term honest handling — no silent fallback, no raw-id chip.
        let membershipIDs = Set(ClickNameCache.shared.rows.map(\.clickID))
        let streamingByClick = Dictionary(ClickNameCache.shared.rows.map { ($0.clickID, $0.streamingEnabled) },
                                          uniquingKeysWith: { first, _ in first })
        // LT-3 (build 1128): the publish picker lists every contributing Click on this photo (membership +
        // family filter). A Click with `streaming_enabled = false` still APPEARS — the Hub already shows
        // it "here" via geo placement, and hiding it made freshly-created Clicks vanish (server default
        // streaming_enabled=false, migration 0052). Arming is blocked in `toggleArm` / `flickPublish`
        // instead; the relay would 403 anyway (Phase-2 `describe(_:for:)` maps that honestly).
        let contributing = frame.contributingClickIDs
            .filter { !isFamilyClick($0) }
            .filter { membershipIDs.contains($0) }
        // #region agent log
        // LT3-H3 + LT3-H4 + LT3-H5 + LT3-H6: log the picker's data sources at band-build time. H6:
        // how many frame-contributing bands are streaming-off (visible but not armable)? H4: a new
        // Click only appears if a NEW capture included it in contributingClickIDs (ADR-0014 freeze).
        let streamingOffBandCount = contributing.filter { streamingByClick[$0] != true }.count
        F6LT3DebugLog.event("validBands.build", hypothesisId: "LT3-H3/LT3-H4/LT3-H5/LT3-H6",
                            clickID: F6LT3DebugLog.lastCreatedClickID,
                            payload: ["frameContributingCount": frame.contributingClickIDs.count,
                                      "membershipRowsCount": membershipIDs.count,
                                      "bandsAfterFilterCount": contributing.count,
                                      "streamingOffBandCount": streamingOffBandCount,
                                      "newClickInFrameContributing": frame.contributingClickIDs.contains(F6LT3DebugLog.lastCreatedClickID ?? UUID()),
                                      "newClickInMembership": membershipIDs.contains(F6LT3DebugLog.lastCreatedClickID ?? UUID())])
        // #endregion
        func band(_ id: UUID) -> LightTablePublishBand {
            LightTablePublishBand(id: id, name: clickName(id), isMyPhotos: false,
                                  armed: armedClicks.contains(id),
                                  hasFaces: coverage(of: frame, in: id) > 0,
                                  pinned: pinnedClicks.contains(id),
                                  streamingEnabled: streamingByClick[id] == true)
        }
        let clickBands = contributing.map(band)
        // PINNED group (stable): pinned contributing Clicks in contributing order, then Apple Photos (always
        // pinned) anchored at the end of the pinned group.
        let pinnedClickBands = clickBands.filter { $0.pinned }
        let pinnedGroup = pinnedClickBands + [myPhotosBand]
        // UNPINNED group: green candidates (faces present) float up, then the rest. (My Photos is never here —
        // it is always pinned.)
        let unpinned = clickBands.filter { !$0.pinned }
        let greenCandidates = unpinned.filter { $0.hasFaces }
        let rest = unpinned.filter { !$0.hasFaces }
        return pinnedGroup + greenCandidates + rest
    }

    private var myPhotosBand: LightTablePublishBand {
        LightTablePublishBand(id: myPhotosID, name: "My Photos", isMyPhotos: true,
                              armed: armedClicks.contains(myPhotosID), hasFaces: false,
                              pinned: true)   // ADR-0028: Apple Photos is pinned by default + unpinnable.
    }

    func isMyPhotos(_ id: UUID) -> Bool { id == myPhotosID }

    /// True when the current photo has NO publishable Click destination — only My Photos is valid, and the
    /// rack shows the inert "No Click to publish into" placeholder (§13.2 fail-closed). #480 (corrected,
    /// build 892): honour the family filter, so a frame whose only contributing Click is the FAMILY Click
    /// reads as zero-Click (its sole destination was hidden); a peer Click present = NOT zero.
    func isZeroClick(_ frame: LightTableFrame?) -> Bool {
        guard let frame else { return true }
        return frame.contributingClickIDs.allSatisfy { isFamilyClick($0) }
    }

    /// RED state for `band` on `frame` (INV-2): armed, but this photo has zero recognised faces for it.
    /// Advisory only — it still publishes. Never true for My Photos (a save, not a recognition target).
    func isArmedButEmpty(_ band: LightTablePublishBand, frame: LightTableFrame?) -> Bool {
        guard !band.isMyPhotos, band.armed, let frame else { return false }
        return coverage(of: frame, in: band.id) == 0
    }

    /// GREEN state for `band` on `frame` (INV-2): a candidate — unarmed but this photo HAS faces for it.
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
        guard frame.contributingClickIDs.contains(click) else { return 0 }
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
        guard frame.contributingClickIDs.contains(click) else { return [] }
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
    /// ALSO refreshes the cached per-Click distribute map for THIS frame's contributing Clicks, so the sync
    /// `coverage()` on the hot render path always reads a fresh-enough cache without ever blocking (the read is
    /// async + off the render). Until a Click's read lands it is absent from the cache → counts ZERO coverage
    /// (fail-closed: an unread Click reads as "no one cleared", never as everyone-clear).
    func setCurrentFrame(_ frame: LightTableFrame?) {
        currentFrameID = frame?.id
        refreshDistribute(for: frame)
    }

    /// Refresh `distributeCache` for `frame`'s contributing Clicks from the async `distributeByClick` read,
    /// off the hot path. Cancels any in-flight refresh so a stale read never clobbers a newer centred frame.
    /// Each Click writes into the cache as its read lands (an empty map on a failed/empty read — fail-closed,
    /// so that Click's bands read zero coverage until a successful read replaces it).
    private func refreshDistribute(for frame: LightTableFrame?) {
        distributeRefreshTask?.cancel()
        guard let frame else { return }
        // Honour the SAME family filter the bands use — a family Click is never a publish destination, so it
        // needs no distribute read.
        let clicks = frame.contributingClickIDs.filter { !isFamilyClick($0) }
        guard !clicks.isEmpty else { return }
        distributeRefreshTask = Task { [weak self] in
            for clickID in clicks {
                guard let self else { return }
                let map = await self.distributeByClick(clickID)
                if Task.isCancelled { return }
                self.distributeCache[clickID] = map
            }
        }
    }

    /// Toggle a band's STICKY armed state. Arming sticks across photos; disarming sticks until re-armed.
    /// My Photos is armable the same way (its valid for any frame). Only valid bands toggle. A Click
    /// band with streaming off is visible in the picker but NOT armable — the relay would 403.
    func toggleArm(_ id: UUID, for frame: LightTableFrame?) {
        let valid = Set(validBands(for: frame).map(\.id))
        guard valid.contains(id) else { return }
        if id != myPhotosID,
           ClickNameCache.shared.rows.first(where: { $0.clickID == id })?.streamingEnabled != true {
            rejectionPulse &+= 1
            flash("Turn on streaming for this Click first")
            Haptics.cutTear()
            return
        }
        if armedClicks.contains(id) { armedClicks.remove(id) } else { armedClicks.insert(id) }
    }

    func isArmed(_ id: UUID) -> Bool { armedClicks.contains(id) }

    // MARK: Pin (ADR-0028 — position/visibility; orthogonal to arm; Apple Photos pinned + unpinnable)

    /// Toggle a stream's PINNED state. Pinning sticks across photos (like arming): a pinned stream holds its
    /// slot until the user manually un-pins it. APPLE PHOTOS IS UNPINNABLE — `togglePin(myPhotosID)` is a
    /// deliberate no-op, so My Photos always holds its position through the SAME pin machinery (a flag that
    /// forbids un-pinning, not a parallel special case). Only valid streams toggle.
    func togglePin(_ id: UUID, for frame: LightTableFrame?) {
        guard id != myPhotosID else { return }   // Apple Photos cannot be un-pinned (it ships pinned).
        let valid = Set(validBands(for: frame).map(\.id))
        guard valid.contains(id) else { return }
        if pinnedClicks.contains(id) { pinnedClicks.remove(id) } else { pinnedClicks.insert(id) }
    }

    func isPinned(_ id: UUID) -> Bool { pinnedClicks.contains(id) }

    /// Build 1115: resolves a band id (a Click id, or the My Photos pseudo-id) to its display name — used by
    /// the rack to title the tap-on-red-icon failure popup. My Photos resolves to "My Photos"; a Click id
    /// resolves through the host `clickName` closure (the SAME source the bands + provenance report use, so
    /// the popup title agrees with the chip label). Public so `PublishBandRack` can read it from `model`.
    func name(for bandID: UUID) -> String {
        bandID == myPhotosID ? "My Photos" : clickName(bandID)
    }

    /// Apple Photos is pinned-and-UNPINNABLE; every other stream's pin can be toggled. The selection view reads
    /// this to suppress the un-pin affordance on the Apple Photos chip (it shows pinned, with no toggle).
    func isPinUnchangeable(_ id: UUID) -> Bool { id == myPhotosID }

    // MARK: The downward flick — Publish to the CURRENT sticky armed set (no re-derive at flick time)

    /// Dispatch the current photo to every band that is BOTH sticky-armed AND a valid target for this photo.
    /// Returns false (and fires the fail-loud path) when nothing is armed-and-valid, so the view can spring
    /// the photo back. Click bands publish through the relay (real upload, real progress); the My Photos band
    /// routes through the leak-boundary save. A multi-band flick shares ONE idempotency batch (PROTOCOL §11.14).
    @discardableResult
    func flickPublish(_ frame: LightTableFrame, photoRect: CGRect? = nil) -> Bool {
        // `photoRect` (build 902): the flicked photo's on-screen rect, snapshotted by the host at flick time —
        // frozen onto the teleport so the DRAIN survives the OPTIMISTIC removal of the frame from the strip.
        // The valid targets for THIS photo, in band order. NEVER recompute arming here — just intersect the
        // sticky armed set with what this photo can actually receive (the INV-1 flick-time-wipe fix).
        // Streaming-off Clicks are visible in the picker but never publish targets (relay 403).
        let streamingIDs = Set(ClickNameCache.shared.rows.filter(\.streamingEnabled).map(\.clickID))
        let validClickTargets: [UUID] = frame.contributingClickIDs.filter {
            armedClicks.contains($0) && streamingIDs.contains($0)
        }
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
    ///   1. PREP  (`myPhotosPrepDuration`, 1s) — `.sealing` so the glyph chases the comet (indeterminate),
    ///      mirroring a stream lane's seal, before the determinate fill starts. (Streams seal for real off-main;
    ///      My Photos has no seal, so this is a pure visual prep beat.)
    ///   2. TRAVEL (`myPhotosSimDuration`, 3s) — `.uploading`, the determinate border-trace 0→1 fill.
    ///   3. ACK   (`myPhotosAckDuration`, 1s)  — `.chasing` (full border + lapping comet), mirroring a stream's
    ///      awaiting-ack beat, before departure.
    /// DEPART is GATED on the REAL save: success → depart after the ack; failure → freeze + error (fail-loud).
    private func startMyPhotosSave(frame: LightTableFrame) {
        let band = myPhotosID
        let glyphID = UUID()
        // TELEPORTING (build 898): same teleport entry as a stream lane — the photo drains + reconstitutes into
        // the lane middle over `teleportDuration`. Spawn `.sealing` so that the MOMENT the teleport reveals the
        // glyph it is in the PREP (chase) beat, not a static fill — the in-lane 1/3/1 schedule below then runs.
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

            // 1) PREP (1s): hold in the `.sealing` chase — a "preparing" beat before the fill. The glyph already
            //    spawned `.sealing`; just hold for the prep duration so the determinate fill doesn't start at once.
            try? await Task.sleep(nanoseconds: UInt64(self.myPhotosPrepDuration * 1_000_000_000))
            if Task.isCancelled { return }

            // 2) TRAVEL (3s): flip to the determinate fill and pace the SIMULATED border-trace 0→1. Stepped on a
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
                // 3) ACK (1s): enter the `.chasing` confirmation beat (full border + lapping comet), then depart.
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
                // The red-icon tap popup is the single durable failure surface (build 1116): no transient
                // `flash(...)` banner here, to avoid double-signalling the same failure.
                self.markFailed(glyphID, in: band, reason: "the save didn't write anything to Apple Photos")
                Haptics.cutTear()
                self.resolveDelivery(frameID: frame.id, success: false)   // build 901 — keep the photo
            }
        }
        attachTask(task, to: glyphID, in: band)
    }

    /// Launch one publish upload into `clickID`: spawn the glyph at the upstream edge, drive its drift/ring
    /// from REAL byte progress, and depart it ONLY on the relay's success result (server ack). Fail-loud
    /// freezes the glyph in place. The glyph holds the spawning `Task` so a catch can cancel the upload.
    private func startPublish(frame: LightTableFrame, into clickID: UUID, batch: UUID, firstTime: Bool) {
        let glyphID = UUID()   // a local render handle until the server mints the real BlobID
        // Spawn IMMEDIATELY on the flick in `.sealing` (build 897): the off-main seal runs while the glyph
        // chases the comet, so it is never static during sealing. The first real onProgress byte flips it to
        // `.uploading` (the determinate fill). This is why the seal is off the main actor — so this animates.
        // TELEPORTING (build 898): the teleport overlay draws the glyph reconstituting at the lane middle until
        // the teleport completes; the lane traveler render skips it until then. The seal runs underneath.
        let glyph = LightTableFlowingGlyph(id: glyphID, frameID: frame.id, phase: .sealing, teleporting: true)
        flowing[clickID, default: []].append(glyph)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                // Real upload + real progress. The glyph's drift + ring track `setProgress`; the relay only
                // returns once the bytes are on the server (the true two-ticks).
                let blob = try await self.relay.publishStreamBlob(
                    capture: self.streamCapture(for: frame, into: clickID),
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
            } catch {
                // FAIL LOUD — freeze the glyph where the bytes stopped; it does NOT slide off (that would
                // falsely read as delivered). Ring + position stay frozen; the rejection haptic fires.
                // The red-icon tap popup is the single durable failure surface (build 1116): no transient
                // `flash(...)` banner here — the reason lives on the glyph via `markFailed` and the popup
                // reads it, so the failure isn't double-signalled.
                let reason = self.describe(error, for: clickID)
                self.markFailed(glyphID, in: clickID, reason: reason)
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
    private func streamCapture(for frame: LightTableFrame, into click: UUID) -> StreamCapture {
        StreamCapture(id: frame.id,
                      contributingClickIDs: frame.contributingClickIDs,
                      coverageByClick: Dictionary(uniqueKeysWithValues:
                        frame.contributingClickIDs.map { ($0, coverage(of: frame, in: $0)) }),
                      // The per-Click kept-clear subject ids — the SAME face set the coverage counts, so the
                      // relay's `p_subject_person_ids` (and the `'mine'` delivery gate) agree with the chip. The
                      // client picks the published Click's list at publish time (`subjectPersonIDs(in:)`).
                      subjectPersonIDsByClick: Dictionary(uniqueKeysWithValues:
                        frame.contributingClickIDs.map { ($0, subjectIDs(of: frame, in: $0)) }),
                      faceCount: frame.faces.count,
                      renderSeed: abs(frame.id.hashValue % 7))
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

    private func markFailed(_ glyphID: UUID, in band: UUID, reason: String) {
        guard var glyphs = flowing[band], let i = glyphs.firstIndex(where: { $0.id == glyphID }) else { return }
        glyphs[i].phase = .failed
        glyphs[i].failureReason = reason
        glyphs[i].task = nil
        flowing[band] = glyphs
    }

    private func attachTask(_ task: Task<Void, Never>, to glyphID: UUID, in band: UUID) {
        guard var glyphs = flowing[band], let i = glyphs.firstIndex(where: { $0.id == glyphID }) else { return }
        glyphs[i].task = task
        flowing[band] = glyphs
    }

    private func depart(_ glyphID: UUID, in band: UUID) {
        flowing[band]?.removeAll { $0.id == glyphID }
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
            flash("Caught it — upload cancelled")
            Haptics.tap()
        case .failed:
            flowing[band]?.removeAll { $0.id == glyph.id }
        case .delivered:
            flowing[band]?.removeAll { $0.id == glyph.id }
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

    // MARK: Helpers

    /// Map a publish-path error to the honest, plain-English string the red-icon popup shows. The
    /// `forClick` id disambiguates a generic `.forbidden` (a 403 from `authorize_stream_upload`, which
    /// returns a single boolean and does NOT distinguish `can_capture=false` from `streaming_enabled=false`)
    /// using `ClickNameCache`'s per-Click `streamingEnabled` / `canCapture`: streaming-off names the
    /// real cause; can_capture=false names "not a capture-authorized member"; otherwise a honest generic
    /// "not allowed". The long-term fix is a server-side error-code distinction + protocol note.
    private func describe(_ error: Error, for clickID: UUID? = nil) -> String {
        switch error {
        case StreamRelayError.staleGroupKeyVersion: return "group key out of date — re-sync"
        case StreamRelayError.groupKeyUnavailable:  return "couldn't get this Click's key"
        case StreamRelayError.notAMember:           return "not a member"
        case StreamRelayError.streamingDisabled:    return "streaming is off for this Click"
        case StreamRelayError.forbidden:
            // Best-effort client-side disambiguation of the server's single-boolean 403.
            if let id = clickID, let row = ClickNameCache.shared.rows.first(where: { $0.clickID == id }) {
                if !row.streamingEnabled { return "streaming is off for this Click" }
                if !row.canCapture { return "not a capture-authorized member of this Click" }
            }
            return "not allowed to publish here"
        case StreamRelayError.nothingToPublish:     return "nothing to publish"
        case StreamRelayError.cannotDecrypt:        return "couldn't seal this photo"
        default:                                    return "upload didn't finish"
        }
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
    /// and the faces-in-this-photo reorder of unpinned streams, ADR-0028).
    let hasFaces: Bool
    /// ADR-0028: pinned holds the stream's position in the selection (orthogonal to `armed`). Apple Photos is
    /// always pinned. Defaulted false so existing constructors / tests that don't pass it compile unchanged.
    var pinned: Bool = false
    /// False when this Click's streaming is off — the band is visible but not armable (LT-3).
    var streamingEnabled: Bool = true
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
// (The My Photos LOCAL save runs a SIMULATED schedule, build 911: spawns `.sealing` for a 1s PREP chase →
//  `.uploading` 3s determinate fill → `.chasing` 1s ACK → `.delivered` depart; no relay seal/ack — the local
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
    /// The in-flight upload task (present only while `.uploading`) so a catch can abort the upload. Excluded
    /// from `Equatable` (a `Task` isn't `Equatable`; identity + phase + progress define UI equality).
    var task: Task<Void, Never>? = nil

    static func == (lhs: LightTableFlowingGlyph, rhs: LightTableFlowingGlyph) -> Bool {
        lhs.id == rhs.id && lhs.frameID == rhs.frameID && lhs.progress == rhs.progress
            && lhs.phase == rhs.phase && lhs.blobID == rhs.blobID && lhs.version == rhs.version
            && lhs.teleporting == rhs.teleporting && lhs.failureReason == rhs.failureReason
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
    /// Build 902: the FROZEN on-screen rect of the flicked photo, snapshotted at flick time (in the host's
    /// `teleportSpace`). Because the frame is OPTIMISTICALLY removed from the strip on flick (so swiping isn't
    /// blocked), the live strip-photo-rect preference is gone immediately — so the DRAIN reads this frozen
    /// snapshot instead. nil only if the host had no captured rect yet (the overlay then no-ops the drain).
    let frozenPhotoRect: CGRect?
    /// Vestigial model-side mirror (kept for source compatibility); the overlay drives `p` off the clock now.
    var p: Double = 0
}
