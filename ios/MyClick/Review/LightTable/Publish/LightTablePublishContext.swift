import SwiftUI
import Combine

// MARK: - PublishContext — the §13 Publish wiring the host hands the Light Table
//
// The Light Table itself stays UI-only; this struct carries the streaming relay seam, the on-device
// Click-name resolver, and the first-publish blast-radius counts in from the host (`ViewfinderView`). It is
// optional on `LightTableView` so existing call sites (the repro harness, tests, previews) compile unchanged;
// when absent the band rack runs against an in-memory mock relay so it still renders structurally.

@MainActor
struct PublishContext {
    /// The swappable streaming relay (the live Supabase client on the real host, the mock in dev rigs).
    let relay: StreamRelayApiClient
    /// Resolves an opaque Click id → its on-device display name (the relay never sees the name).
    let clickName: (UUID) -> String
    /// #480 (corrected, build 892): LIVE "is this the FAMILY Click?" — true for the `category == .family`
    /// Click only. The band rack hides ONLY the family Click (the SAME signal the Clicks list uses to hide
    /// My Family); a peer/school Click ALWAYS shows, even single-member. My Photos still stands.
    let isFamilyClick: (UUID) -> Bool
    /// First-publish blast-radius copy: Click id → subscriber count, for the one-time confirm. Empty until
    /// the real subscriber count lands; absent ids fall back to a generic note.
    let blastRadius: [UUID: Int]
    /// Active non-family Clicks with `streaming_enabled == true` from `list_my_clicks()`, in server list order.
    /// The publish model's destination bands read this (not `LightTableFrame.contributingClickIDs`).
    let streamingClickIDs: [UUID]
    /// A FRESH per-Click read of per-CHILD distribution consent, keyed by SERVER person id → `distribute`.
    /// Given a Click id, returns `[personID: distribute]` for that Click's recognised people — or `nil` when
    /// the read FAILED (network/server error), which is DISTINCT from a successful read that is genuinely
    /// empty ("nobody consented" is valid data). The publish model's cache uses this distinction: a failed
    /// read keeps the last-known-good map (marked stale) instead of clobbering it with an error artefact,
    /// while a never-loaded Click stays fail-closed (zero coverage, subjects obscured). The SAME underlying
    /// server read backs the seal path (the relay's `distributeByPerson`, where an error still resolves as
    /// empty → over-blur, never a leak) and the on-device coverage chip. Defaults to the always-empty
    /// SUCCESSFUL reader so the mock / repro contexts compile (and read everyone as sharing-off — safe).
    let distributeByClick: (UUID) async -> [UUID: Bool]?
    /// OFFLINE LAUNCH HYDRATION (offline hardening, 2026-07-08): the persisted hub snapshot's
    /// within-tolerance consent maps, read once when the publish model is built and seeded into its
    /// `distributeCache` as LOADED — so a cold offline launch resolves lens verdicts / coverage chips /
    /// seals from the last successful reads instead of fail-closed obscuring everything. Defaults to
    /// empty (mock / repro / test contexts hydrate nothing).
    let snapshotDistribute: () async -> [UUID: [UUID: Bool]]

    init(relay: StreamRelayApiClient,
         clickName: @escaping (UUID) -> String,
         isFamilyClick: @escaping (UUID) -> Bool = { _ in false },
         blastRadius: [UUID: Int] = [:],
         streamingClickIDs: [UUID] = [],
         distributeByClick: @escaping (UUID) async -> [UUID: Bool]? = { _ in [:] },
         snapshotDistribute: @escaping () async -> [UUID: [UUID: Bool]] = { [:] }) {
        self.relay = relay
        self.clickName = clickName
        self.isFamilyClick = isFamilyClick
        self.blastRadius = blastRadius
        self.streamingClickIDs = streamingClickIDs
        self.distributeByClick = distributeByClick
        self.snapshotDistribute = snapshotDistribute
    }

    // MARK: - The LIVE Publish context (INV-3) — the default for the real Light Table
    //
    // The real Light Table publishes through the LIVE `SupabaseStreamRelayApiClient` (the same staging
    // relay + device-side crypto the StreamingUIRig builds), so a downward flick actually seals the
    // reviewed obscured copy, uploads its ciphertext to the private `stream-blobs` bucket (with REAL byte
    // progress, INV-4), and lands the `publish_stream_blob` row. The mock path stays available behind the
    // `-StreamingPublishMock` launch arg for feel-only testing on the camera-less simulator.

    /// `true` when the operator explicitly asked for the in-memory mock relay (feel-only / sim) instead of
    /// the live Supabase client. The DEFAULT for the real Light Table is LIVE (so a flick uploads).
    static var useMockRelay: Bool {
        ProcessInfo.processInfo.arguments.contains("-StreamingPublishMock")
    }

    /// Build the Publish context for the REAL Light Table. Unless `-StreamingPublishMock` is set, this is the
    /// LIVE relay, constructed exactly like the rig's real-pocket path:
    ///   - clickWorld   = the camera's contributing Clicks (mapped to `StreamClick`), so the relay can resolve
    ///                    Click facets WITHOUT ever seeing a name (the relay is blind).
    ///   - captureWorld = empty (the Light Table publishes by frame id; the byte path resolves the obscured
    ///                    bytes from the pocket by capture id = frame id, not from a vended capture list).
    ///   - crypto       = `Backend.crypto` (the held group-key source for seal).
    ///   - pocket       = the open Light Table pocket store (the reviewed obscured bytes + face set).
    ///   - captureToPocketID = identity (StreamCapture.id == frame.id == pocket id).
    ///   - currentGroupKeyVersionID = the Click's current held group-key version (the publish gate's arg).
    ///   - distributeByPerson = the REAL per-Click read of per-CHILD distribution consent (keyed by SERVER
    ///                    person id → `distribute`), via `list_click_recognised_people`. FAIL-CLOSED: on any
    ///                    error it returns an EMPTY map, so every subject resolves unknown → blurred (over-
    ///                    blur, never a leak). The SAME read backs the on-device coverage chip (the model),
    ///                    so the band count and the published pixels agree.
    //
    // LIVE NAME (rename bug fix): the band's Click name resolves through `liveClickName`, a closure the
    // host hands in that reads the CURRENT `contributingClicks` at call time — NOT a dictionary frozen at
    // build time. The camera model re-decrypts the roster (and so re-derives `contributingClicks` with the
    // new name) on every `onAppear` / scene-active `refreshRoster()`, so a rename done in the Clicks
    // settings reaches the band the next render WITHOUT relaunching. The `contributingClicks` snapshot is
    // still used to build the relay's `clickWorld` (the relay is blind — those names never surface; only the
    // opaque ids let it resolve facets), so a stale name there is harmless. Names stay on-device only.
    //
    // FAMILY FILTER (#480, corrected build 892): `liveFamilyClick` reads the camera model's live
    // `familyClickIDs` by id at call time, so ONLY the family Click is dropped from the Publish bands (the
    // SAME signal the Clicks list uses to hide My Family). A peer/school Click ALWAYS shows, even
    // single-member. On-device only.
    @MainActor
    static func live(contributingClicks: [(clickID: UUID, name: String)],
                     streamingClickIDs: [UUID],
                     liveClickName: @escaping (UUID) -> String?,
                     liveFamilyClick: @escaping (UUID) -> Bool,
                     pocket: EncryptedPocketStore?) -> PublishContext {
        // Resolve LIVE from the host's current roster; fall back to the id prefix only when the Click is no
        // longer in the contributing set (e.g. it dropped out of premises since the table opened).
        let clickName: (UUID) -> String = { liveClickName($0) ?? String($0.uuidString.prefix(8)) }

        // THE ONE real per-Click distribution read — keyed by SERVER person id → `distribute` — shared by the
        // seal path (the relay) and the on-device coverage chip (the model), so they never disagree. A read
        // FAILURE returns nil (distinct from a successful empty map): the model keeps the last-known-good
        // map for that Click instead of clobbering it with an error artefact (the build-1513 "randomly
        // wrong per photo" over-blur), while a never-loaded Click stays fail-closed (zero coverage, subjects
        // obscured). `list_click_recognised_people` is member-gated server-side and already carries
        // `distribute` (migration 0052).
        // OFFLINE HARDENING (2026-07-08): the read now write-throughs + falls back via the encrypted hub
        // snapshot (`DistributeConsentSnapshot`):
        //   * a SUCCESSFUL live read records its map into the snapshot (so the next cold launch — online
        //     or offline — starts from the last real data);
        //   * a FAILED live read falls back to the snapshot copy IFF it is within the 24h tolerance —
        //     served as a SUCCESS, because it IS the last successful read at an age the in-session cache
        //     would have served anyway. Beyond tolerance (or never recorded) the failure stays nil: the
        //     model keeps last-known-good in memory (57be119e) or reads not-loaded (fail-closed).
        let snapshotConsent = DistributeConsentSnapshot()
        let distributeByClick: (UUID) async -> [UUID: Bool]? = { clickID in
            guard let rows = try? await Backend.api.listClickRecognisedPeople(clickID: clickID) else {
                return await snapshotConsent.usableMap(clickID: clickID)
            }
            let map = Dictionary(rows.map { ($0.personID, $0.distribute) }, uniquingKeysWith: { $1 })
            await snapshotConsent.recordSuccessfulRead(clickID: clickID, map: map)
            return map
        }
        // The SEAL path's view of the same read: an error with NO usable snapshot copy resolves as EMPTY
        // (every subject unknown → re-blurred at seal — over-blur, never a leak). Within the snapshot's
        // 24h tolerance the seal DOES accept the persisted last-successful read (offline hardening,
        // 2026-07-08): it is the same data, at the same freshness bar, as the in-session cache the seal
        // has always trusted between reads — the offline requirement makes this the honest equivalence,
        // and beyond tolerance the fallback vanishes and the seal is back to over-blur.
        let sealDistributeByPerson: (UUID) async -> [UUID: Bool] = { clickID in
            await distributeByClick(clickID) ?? [:]
        }

        if useMockRelay || pocket == nil {
            // Feel-only / no-pocket fallback: the in-memory mock so the rack still renders + flicks. The real
            // distribute read still flows in so a mock-relay session shows truthful coverage counts.
            let mock = MockStreamRelayApiClient()
            return PublishContext(relay: mock, clickName: { mock.clickName($0) },
                                  isFamilyClick: liveFamilyClick, streamingClickIDs: streamingClickIDs,
                                  distributeByClick: distributeByClick,
                                  snapshotDistribute: { await snapshotConsent.usableMaps() })
        }

        let clickWorld: [StreamClick] = contributingClicks.map {
            StreamClick(id: $0.clickID, name: $0.name)
        }
        let relay = SupabaseStreamRelayApiClient(
            clickWorld: clickWorld,
            captureWorld: [],
            currentGroupKeyVersionID: { clickID in
                (try? await Backend.crypto.heldGroupKeyVersion(forClick: clickID))??.versionID
            },
            crypto: Backend.crypto,
            pocket: pocket,
            captureToPocketID: { $0 },   // StreamCapture.id == frame.id == pocket id
            distributeByPerson: sealDistributeByPerson)   // the REAL per-child read (fail-closed empty on error at SEAL)
        return PublishContext(relay: relay, clickName: clickName,
                              isFamilyClick: liveFamilyClick, streamingClickIDs: streamingClickIDs,
                              distributeByClick: distributeByClick,
                              snapshotDistribute: { await snapshotConsent.usableMaps() })
    }
}

// MARK: - PublishModelHolder — the lazy @StateObject seat for the publish model
//
// `LightTableView` uses the synthesized memberwise initializer (no explicit `init`), so a `@StateObject`
// `LightTablePublishModel` cannot be seeded from `publishContext` at init time. This stable holder is the
// `@StateObject`; the view calls `configure(...)` once on first appear to populate `model` from the context
// (or the mock fallback). Until then `model` is nil and the rack renders empty.

@MainActor
final class PublishModelHolder: ObservableObject {
    @Published private(set) var model: LightTablePublishModel?

    /// Build 900: FORWARD the inner model's change notifications up through the holder. `LightTableView`
    /// observes the holder (`@StateObject publishHost`), but a nested `ObservableObject`'s `@Published`
    /// changes (e.g. `model.teleport` ticking p:0→1, or `model.flowing`) do NOT auto-propagate to the parent.
    /// Without this, the host's teleport-driven views — the ROOT teleport overlay (reads `teleport.p`) and the
    /// "hide the real strip negative while teleporting" gate (reads `teleport.frameID`) — would never re-render
    /// as the teleport advances: the drain would stay full and the double would persist. This subscription
    /// re-emits the holder's `objectWillChange` on every inner change so the host stays in lock-step.
    private var modelObservation: AnyCancellable?

    /// Build the publish model once, from the host context (or the mock fallback). Idempotent: a second call
    /// is a no-op so re-appears don't discard in-flight flowing-river / arming state. Build 901:
    /// `onPublishOutcome` is the host's per-frame consume/restore sink (fired once all armed destinations
    /// resolve — success → consume the frame, failure → restore it).
    func configure(context: PublishContext?,
                   saveToMyPhotos: @escaping (UUID) async -> Bool,
                   onPublishOutcome: @escaping (_ frameID: UUID, _ success: Bool) -> Void = { _, _ in },
                   onTeleportEnd: @escaping (_ frameID: UUID) -> Void = { _ in },
                   onRetryArmed: @escaping (_ frameID: UUID) -> Void = { _ in }) {
        // #region agent log
        // LT3-H5: log that the publish model is being built ONCE (the lazy @StateObject seat). The
        // relay's `clickWorld` is built from `contributingClicks` at PublishContext.live call time
        // and FROZEN here for the session — a new Click created after this point won't enter the
        // relay's clickWorld, even though the band list (validBands) reads the LIVE
        // ClickNameCache. If a device shows "no new band" and this line predates the create, the
        // relay clickWorld is stale (but validBands should still show the band for new captures).
        F6LT3DebugLog.event("publishHolder.configure", hypothesisId: "LT3-H5",
                            clickID: F6LT3DebugLog.lastCreatedClickID,
                            payload: ["hasContext": context != nil,
                                      "wasAlreadyBuilt": model != nil])
        // #endregion
        guard model == nil else { return }
        if let context {
            model = LightTablePublishModel(relay: context.relay,
                                           clickName: context.clickName,
                                           isFamilyClick: context.isFamilyClick,
                                           streamingClickIDs: context.streamingClickIDs,
                                           saveToMyPhotos: saveToMyPhotos,
                                           onPublishOutcome: onPublishOutcome,
                                           onTeleportEnd: onTeleportEnd,
                                           onRetryArmed: onRetryArmed,
                                           blastRadius: context.blastRadius,
                                           // The SAME real per-Click distribute read the seal path uses — so the
                                           // on-device coverage chip and the published pixels agree (fail-closed).
                                           distributeByClick: context.distributeByClick)
        } else {
            // No host context (repro harness / tests / previews): a mock relay so the rack still renders.
            let mock = MockStreamRelayApiClient()
            model = LightTablePublishModel(relay: mock,
                                           clickName: { mock.clickName($0) },
                                           saveToMyPhotos: saveToMyPhotos,
                                           onPublishOutcome: onPublishOutcome,
                                           onTeleportEnd: onTeleportEnd,
                                           onRetryArmed: onRetryArmed,
                                           blastRadius: [:],
                                           // No-host (repro / preview / tests) path: an isolated defaults suite
                                           // so the mock model never reads or writes the real armed intent (K28).
                                           armedStore: ArmedClicksStore(
                                               defaults: UserDefaults(suiteName: "lightTablePublish.mock.armed") ?? .standard))
        }
        // Forward the inner model's changes up so the host re-renders the teleport overlay + the negative hide.
        if let model {
            modelObservation = model.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        }
        // OFFLINE LAUNCH HYDRATION (offline hardening, 2026-07-08): seed the fresh model's distribute
        // cache from the persisted hub snapshot's within-tolerance consent maps. Async (the snapshot read
        // resolves the account id off-main) and strictly non-clobbering — a live read that lands first
        // wins; the seed only fills Clicks with no entry yet. On a cold OFFLINE launch this is what makes
        // lens verdicts, chip coverage counts, and seals work at all (fail-closed over-blur otherwise).
        if let context, let model {
            Task { [weak model] in
                let maps = await context.snapshotDistribute()
                guard !maps.isEmpty else { return }
                model?.seedDistributeCache(maps)
            }
        }
    }

    /// Sync live streaming destinations from the host (`ViewfinderModel.streamingClickIDs`) without rebuilding
    /// the publish model — preserves in-flight uploads + sticky arm state for survivors.
    func syncStreamingDestinations(_ ids: [UUID]) {
        model?.updateStreamingDestinations(ids)
    }
}
