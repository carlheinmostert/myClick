#if DEBUG
import SwiftUI

// MARK: - StreamingUIRig — the dev-gated entry into the PRODUCTION Streaming surfaces
//
// This is the PRODUCTION streaming UI (StreamingUI/), not the throwaway prototype. It is reached on the
// camera-less simulator exactly like every other dev rig in MyClickApp.rootView: a `#if DEBUG` +
// launch-argument gate that swaps this root in instead of the camera scene (which fatal-errors on a
// camera-less sim). It is ADDITIVE and ISOLATED — it touches no crypto, no relay, no Supabase, no
// networking, and changes nothing about the real Light Table, camera, or capture pipeline.
//
// Launch arguments:
//   -StreamingUI          land on the chooser
//   -StreamingUIPublish   land straight on the Publish (Light Table) surface  (for screenshots)
//   -StreamingUIStream    land straight on the Stream (receive) surface       (for screenshots)
//   -StreamSpineHandleRepro  land on the Stream AND raise the AF71 scrubber-handle tuner (5 live sliders
//                         over the REAL spine: width, fill, rim, gloss, shadow). See SpineHandleTunerPanel.
//   -StreamingUILapsed    make this viewer a lapsed (non-entitled) member, to show the count-only gate
//                         (MOCK only — on the live path entitlement is server-authoritative)
//   -StreamingLive        swap the in-memory Mock for the LIVE Supabase relay client (staging branch).
//                         The mock path is the DEFAULT; this opt-in flips ONLY the relay seam — the views
//                         and view-models are unchanged (they depend on the StreamRelayApiClient protocol).
//
// Composition root: the relay client (Mock by default, the live Supabase client under -StreamingLive) +
// the local-only read store are created ONCE here and handed to both view-models. The swap is exactly
// the one the seam was built for: `MockStreamRelayApiClient()` ↔ `SupabaseStreamRelayApiClient(...)`,
// no view changes. On the live path the control plane (RPCs + the stream-blob-url edge function) is real;
// the byte/crypto plane is honestly stubbed (see SupabaseStreamRelayApiClient).

struct StreamingUIRig: View {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-StreamingUI")
            || ProcessInfo.processInfo.arguments.contains("-StreamingUIPublish")
            || ProcessInfo.processInfo.arguments.contains("-StreamingUIStream")
            || SpineHandleTunerPanel.isActive
    }

    /// True when the live Supabase relay client should be used instead of the in-memory Mock.
    /// Sourced from the launch arg on the rig path; the in-app entry (`liveEntry()`) forces it on.
    static var isLive: Bool { ProcessInfo.processInfo.arguments.contains("-StreamingLive") }

    enum Surface { case chooser, publish, stream }
    static var launchSurface: Surface {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-StreamingUIPublish") { return .publish }
        // AF71 — `-StreamSpineHandleRepro` lands straight on the Stream (where the spine lives) and raises the
        // tuner, so the handle's five feel values are ONE launch arg, not two. Same fold AF69 does for
        // `-LightTableGlazeRepro` on the publish repro.
        if args.contains("-StreamingUIStream") || SpineHandleTunerPanel.isActive { return .stream }
        return .chooser
    }

    /// When non-nil, forces the relay seam to LIVE (and the real-pocket source on) regardless of the
    /// launch args, so the live composition can be entered from code (the in-app Settings entry) and not
    /// only from `-StreamingLive -StreamingLiveRealPocket`. `nil` keeps the launch-arg-driven behaviour.
    private let forcedLive: Bool?

    init() { self.forcedLive = nil; self.landOnStream = false; self.externalStreamBack = nil }
    private init(forcedLive: Bool) {
        self.forcedLive = forcedLive; self.landOnStream = false; self.externalStreamBack = nil
    }

    /// The in-app entry into the SAME live composition the `-StreamingLive -StreamingLiveRealPocket` rig
    /// builds today — no launch args needed. Wraps in a NavigationStack-free root so it can be pushed by a
    /// `NavigationLink` from Settings. The live relay targets the Debug backend (staging, see SupabaseConfig).
    static func liveEntry() -> some View { StreamingUIRig(forcedLive: true) }

    /// The peer-shell entry (§15 edge-handle navigation): the SAME live composition `liveEntry()` builds,
    /// but landing DIRECTLY on the Stream surface (Inbound — `StreamViewModel.side` defaults to `.inbound`)
    /// with NO chooser, and threading an EXTERNAL `onBack` so the Stream's right-edge handle slides the
    /// shell back to the camera instead of returning to the dev chooser. Reuses every bit of the live wiring
    /// (real Supabase relay, real encrypted-pocket byte path, sign-in gating) — it only changes the landing
    /// surface and the back destination.
    static func liveStreamEntry(onBack: @escaping () -> Void) -> some View {
        StreamingUIRig(forcedLive: true, landOnStream: true, externalStreamBack: onBack)
    }

    /// Build the LONG-LIVED live Stream client for the ring (Task A — model hoist). This is EXACTLY the
    /// NON-seeded in-app live composition `StreamingUIRoot.init`'s `else` branch builds for the
    /// `forceLive:true` path (the real ring): a live `SupabaseStreamRelayApiClient` constructed WITH
    /// `crypto: Backend.crypto` (so `subscribedClicks()` reads the account's real streaming Clicks +
    /// decrypts their names, and the receive/outbound DECRYPT path runs), the launch-arg-overridable
    /// `StreamingLiveConfig` world, and the live `currentGroupKeyVersionID` resolver. It does NOT seed a
    /// `StreamingLiveRealPocket` (that stays gated on `StreamingLiveRealPocket.isActive` in the rig path
    /// only — the ring publishes from the camera's Light Table, never from a Stream-seeded pocket). The
    /// config's captures already carry their per-Click subjects on `StreamCapture.subjectPersonIDsByClick`,
    /// identical to the rig's non-seeded branch. Built ONCE by `RingNavShell`'s `@StateObject` holder so the
    /// client + model survive surface switches; only the heavy `StreamView` mounts/unmounts.
    @MainActor
    static func liveStreamClient() -> SupabaseStreamRelayApiClient {
        let mockTemplate = MockStreamRelayApiClient(entitlement: .active)
        let cfg = StreamingLiveConfig.fromLaunchArgs(fallback: mockTemplate)
        // Mirror the rig's non-seeded live branch (no StreamingLiveRealPocket): the captures carry their own
        // subjects, and the client carries Backend.crypto for the account-driven + decrypt paths.
        return SupabaseStreamRelayApiClient(
            clickWorld: cfg.clicks,
            captureWorld: cfg.captures,
            currentGroupKeyVersionID: { clickID in await cfg.groupKeyVersionID(clickID) },
            crypto: Backend.crypto)
    }

    /// When true the rig lands directly on the Stream surface (used by `liveStreamEntry`), skipping the
    /// chooser. `nil`/false keeps the launch-arg-driven landing.
    private let landOnStream: Bool
    /// When non-nil, the Stream surface's back action calls THIS (the shell's slide-to-camera) instead of
    /// returning to the chooser. Only the peer-shell entry sets it.
    private let externalStreamBack: (() -> Void)?

    private init(forcedLive: Bool, landOnStream: Bool, externalStreamBack: @escaping () -> Void) {
        self.forcedLive = forcedLive
        self.landOnStream = landOnStream
        self.externalStreamBack = externalStreamBack
    }

    var body: some View {
        StreamingUIRoot(initial: landOnStream ? .stream : Self.launchSurface,
                        forceLive: forcedLive,
                        externalStreamBack: externalStreamBack)
    }
}

// MARK: - StreamingLiveConfig — the real-staging world the live relay client targets
//
// The live path needs REAL ids from the seeded staging scenario (a Click the test account is a
// can_capture member of, a person it guards, and that Click's current group-key-version id — the
// publish gate's `expected_group_key_version_id`). These are passed as launch args so the rig stays
// generic and no ids are hardcoded into the binary:
//
//   -StreamingLiveClickID            <uuid>   the __ui_demo__ Click
//   -StreamingLiveClickName          <text>   its display name (resolved on-device; relay never sees it)
//   -StreamingLivePersonID           <uuid>   a subject the test account guards (drives the gate)
//   -StreamingLiveGroupKeyVersionID  <uuid>   the Click's CURRENT group_key_version.id (the publish key)
//
// When the args are absent the config falls back to the mock world; the control plane then runs against
// the real gates with mock ids and fails loud (an honest "you didn't point me at a real scenario"),
// never silently succeeding.
struct StreamingLiveConfig {
    let clicks: [StreamClick]
    let captures: [StreamCapture]
    /// capture id → subject person ids (attached so publishes carry real subjects).
    let captureSubjects: [CaptureID: [PersonID]]
    /// click id → current group-key-version id (the publish gate's expected key). A `nil` return fails
    /// the publish loud rather than wrong-keying it.
    private let gkvByClick: [ClickID: UUID]

    func groupKeyVersionID(_ click: ClickID) async -> UUID? { gkvByClick[click] }

    @MainActor
    static func fromLaunchArgs(fallback: MockStreamRelayApiClient) -> StreamingLiveConfig {
        func arg(_ name: String) -> String? {
            let a = ProcessInfo.processInfo.arguments
            guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
            return a[i + 1]
        }
        guard let clickID = arg("-StreamingLiveClickID").flatMap(UUID.init(uuidString:)) else {
            // No real scenario supplied — vend the mock world (control plane will fail loud on real gates).
            return StreamingLiveConfig(
                clicks: fallback.clicks,
                captures: fallback.captures,
                captureSubjects: [:],
                gkvByClick: [:])
        }
        let clickName = arg("-StreamingLiveClickName") ?? "Demo Click"
        let personID = arg("-StreamingLivePersonID").flatMap(UUID.init(uuidString:))
        let gkvID = arg("-StreamingLiveGroupKeyVersionID").flatMap(UUID.init(uuidString:))

        // A single-Click world: the demo Click, with one capture that names the guarded subject so a
        // publish lands a deliverable blob (the `scope='mine'` gate needs the caller to guard a subject).
        // The subject id is carried on the capture's per-Click `subjectPersonIDsByClick` (the relay's
        // `p_subject_person_ids` source), matching its coverage count.
        let demoClick = StreamClick(id: clickID, name: clickName, streamingEnabled: true, streamTTLDays: 30)
        let perClickSubjects: [ClickID: [PersonID]] = personID.map { [clickID: [$0]] } ?? [:]
        let capture = StreamCapture(contributingClickIDs: [clickID],
                                    coverageByClick: [clickID: personID == nil ? 0 : 1],
                                    subjectPersonIDsByClick: perClickSubjects,
                                    faceCount: personID == nil ? 0 : 1, renderSeed: 1)
        let subjects: [CaptureID: [PersonID]] = personID.map { [capture.id: [$0]] } ?? [:]
        return StreamingLiveConfig(
            clicks: [demoClick],
            captures: [capture],
            captureSubjects: subjects,
            gkvByClick: gkvID.map { [clickID: $0] } ?? [:])
    }
}

// MARK: - StreamingLiveRealPocket — seed + list REAL reviewed pocket captures for the live crypto path
//
// The device-crypto publish path needs a REAL reviewed photo in the on-device pocket so its obscured bytes
// can be sealed + uploaded (the StreamingUI `StreamCapture` is otherwise a demo shell with no backing bytes).
// Under `-StreamingLiveRealPocket`, this builds the REAL device pocket store (the same Application Support
// path + sim store key the camera uses), seeds ONE reviewed capture if the pocket is empty — a device-shaped
// image with a single recognised subject whose `FaceRecord.id` is the demo's guarded person id — and lists
// the pocket's captures as `StreamCapture`s whose `id` IS the pocket record id (so the live client's
// `captureToPocketID` resolver is the identity). The seeded subject is sharing-ON in `distributeByPerson`,
// so the first end-to-end test publishes the reviewed copy as-is (no extra blur), proving the full loop;
// flipping it sharing-off would blur that subject (the fail-closed mask), which a follow-on test can drive.
#if DEBUG
@MainActor
struct StreamingLiveRealPocket {
    let store: EncryptedPocketStore
    let captures: [StreamCapture]
    /// capture id (== pocket id) → subject person ids.
    let captureSubjects: [CaptureID: [PersonID]]
    /// The person ids the demo clears for distribution (sharing-ON) for the target Click.
    let clearedSubjects: Set<PersonID>

    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-StreamingLiveRealPocket")
    }

    /// Build the real pocket store, seed one reviewed capture for `personID` if empty, and list captures.
    static func make(clickID: ClickID, personID: PersonID?) -> StreamingLiveRealPocket? {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            let dir = base.appendingPathComponent("pocket", isDirectory: true)
            // The sim store key (the same one the camera's pocket uses outside XCTest), so a seeded item
            // persists across launches and decrypts the same way the real Light Table would.
            let keyProvider: StoreKeyProviding = {
                #if targetEnvironment(simulator)
                if SimulatorDevStoreKeys.isActive { return InMemoryStoreKeyProvider(key: SimulatorDevStoreKeys.pocket) }
                #endif
                return KeychainStoreKeyProvider()
            }()
            let store = try EncryptedPocketStore(directory: dir, keyProvider: keyProvider)
            try store.reconcile()

            // Seed one reviewed capture if the pocket holds none — a device-shaped image with a single
            // recognised subject (id == the demo's guarded person) that stays CLEAR (sharing-on).
            var existing = try store.loadAll()
            if existing.isEmpty {
                let original = DeviceShapedImage.portrait()
                let w = CGFloat(original.width), h = CGFloat(original.height)
                let side = min(w, h) * 0.42
                let faceRect = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
                // A recognised, NOT-hidden subject (it stays clear in the shared copy). Its REAL person id is
                // the demo subject so the publish carries it + the shared-copy build clears it — keyed on
                // `personID` (the masker reads `personID`, not the per-face review `id`).
                let face = FaceRecord(id: UUID(), rect: faceRect, isMatch: true, isHidden: false,
                                      source: "detected", shape: "rect", name: "Demo Subject",
                                      personID: personID)
                // The reviewed render: the original with NO hidden faces blurred (the subject is clear);
                // a stranger would be blurred at review, but this seed has only the one cleared subject.
                let render = original
                _ = try store.putUndecided(original: original, render: render, faces: [face],
                                           mode: "c", clickRefs: [clickID])
                existing = try store.loadAll()
            }

            // List the pocket captures as StreamCaptures whose id == the pocket id (identity resolver).
            var captures: [StreamCapture] = []
            var subjects: [CaptureID: [PersonID]] = [:]
            for item in existing {
                let subjectIDs = item.faces.compactMap { $0.personID }   // the REAL person ids the masker keys on
                captures.append(StreamCapture(id: item.id, contributingClickIDs: [clickID],
                                              coverageByClick: [clickID: subjectIDs.count],
                                              subjectPersonIDsByClick: [clickID: subjectIDs],
                                              faceCount: item.faces.count, renderSeed: 1))
                subjects[item.id] = subjectIDs
            }
            let cleared = Set(personID.map { [$0] } ?? [])
            return StreamingLiveRealPocket(store: store, captures: captures,
                                           captureSubjects: subjects, clearedSubjects: cleared)
        } catch {
            print("[StreamingLiveRealPocket] seed/list failed: \(error)")
            return nil
        }
    }
}
#endif

// MARK: - StreamingPublishProbe — drive the REAL publish byte path without the flick gesture
//
// The simulator cannot drive the publish DragGesture (synthetic swipes emit no intermediate move
// events; documented gotcha), so this launch-arg-gated probe calls the SAME real `publishStreamBlob`
// path the flick would — seal the seeded reviewed pocket photo + upload its ciphertext to the
// `stream-blobs` bucket + `publish_stream_blob` — bypassing only the gesture, never the crypto.
//
// It first closes the on-device key-provisioning gap the SQL seed cannot (the demo doc's blocker):
//   1. `crypto.bootstrap()` mints THIS run's identity keypair (software fallback on the sim) and
//      `create_account` publishes its public half (publish-if-absent; the stale key was cleared on
//      staging so the published key now matches the private key this run holds);
//   2. `GroupKeyService.createAndDistribute` wraps a fresh group key under that identity at version 1
//      — reusing the seed's existing `group_key_version` row (the RPC upserts on (click_id, version))
//      so the wrap lands under the SAME version id the publish gate expects. After this, the publisher
//      HOLDS the Click group key, so `StreamCrypto.seal` (and its own outbound decrypt) succeed.
//
// Fail-LOUD: any step that throws is logged to the dev console and the probe stops — it must never
// silently "succeed" with no blob. Launch arg: `-StreamingPublishProbe`.
#if DEBUG
@MainActor
enum StreamingPublishProbe {
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-StreamingPublishProbe")
    }

    /// Provision this run's identity + group key for the demo Click, then publish the seeded capture.
    /// Returns the published blob id on success (logged), or nil on any failure (also logged).
    @discardableResult
    static func run(api: StreamRelayApiClient, clickID: ClickID, capture: StreamCapture) async -> UUID? {
        do {
            // 1. Establish + publish THIS run's identity key (idempotent; publish-if-absent server-side).
            let pub = try Backend.crypto.bootstrap()
            try await Backend.api.createAccount(
                authRef: "__ui_demo__@myclick.dev",
                identityPubkeyBase64: pub.base64EncodedString())
            print("[PublishProbe] identity published (\(pub.count) bytes)")

            // 2. Distribute the Click group key to self (version 1) so the publisher HOLDS it. Reuses the
            //    seed's existing group_key_version row (upsert on (click_id, version)).
            let myID = try await myAccountID()
            let myPub = try Backend.crypto.ownIdentityPublicKey()
            let distributed = try await Backend.crypto.groupKeyService().createAndDistribute(
                clickID: clickID,
                groupKey: GroupKey.generate(),
                members: [(accountID: myID, identityPublicKey: myPub)])
            print("[PublishProbe] group key distributed: versionID=\(distributed.versionID) version=\(distributed.version)")

            // 3. Confirm self now holds the group key (the seal precondition) — log it.
            let held = try await Backend.crypto.heldGroupKeyVersion(forClick: clickID)
            print("[PublishProbe] heldGroupKeyVersion(forClick:) = \(held.map { "\($0.versionID) v\($0.version)" } ?? "nil")")
            guard held != nil else {
                print("[PublishProbe] ABORT — no held group key after distribute (seal would fail-loud)")
                return nil
            }

            // 4. Drive the REAL publish path (seal → upload ciphertext → publish_stream_blob).
            let blob = try await api.publishStreamBlob(
                capture: capture, into: clickID, publishBatchID: UUID(), onProgress: nil)
            print("[PublishProbe] PUBLISHED blob id=\(blob.id) click=\(blob.clickID) expires=\(blob.expiresAt)")
            return blob.id
        } catch {
            print("[PublishProbe] FAILED: \(error)")
            return nil
        }
    }

    /// Wait briefly for the rig's sign-in `.task` to establish the session before provisioning.
    static func myAccountID() async throws -> UUID {
        for _ in 0..<20 {
            if let id = await Backend.auth.currentAccountID() { return id }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        throw StreamRelayError.notAMember
    }
}
#endif

// MARK: - StreamingTwoAccountProbe — the A→B admit + B-side join, driven headlessly (Stage 2)
//
// The two-account decrypt needs the group key DISTRIBUTED to B's device identity, which can only be
// minted on A's device (it is an ECDH wrap to B's published identity key). So the ordering is fixed and
// driven across two sims by these launch-arg probes (the same real Clicks admit flow the UI uses):
//
//   sim A (after the publish probe, already an admin holding the group key):
//     -StreamingInviteProbe            -> create_invite for the Click; PRINT the token
//     -StreamingAdmitB <bAccountID>    -> distributeCurrentGroupKey(toNewMember:B) + admit_member(B)
//
//   sim B (a fresh account, NO publish probe):
//     -StreamingJoinAsB <inviteToken>  -> bootstrap+publish B's identity, join_click(token); PRINT B's id
//
// Fail-LOUD: every step logs; a throw stops the probe (never a silent half-admit).
#if DEBUG
@MainActor
enum StreamingTwoAccountProbe {
    private static func arg(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    static var inviteActive: Bool { ProcessInfo.processInfo.arguments.contains("-StreamingInviteProbe") }
    static func joinTokenFromArgs() -> String? { arg("-StreamingJoinAsB") }
    static func admitBAccountFromArgs() -> UUID? { arg("-StreamingAdmitB").flatMap(UUID.init(uuidString:)) }
    /// The Click id from `-StreamingLiveClickID` — used by the B-side join + the admit probe, which run
    /// without a real pocket (so `probeClickID` is nil on those launches).
    static func clickIDFromArgs() -> ClickID? { arg("-StreamingLiveClickID").flatMap(UUID.init(uuidString:)) }

    /// A-side: mint an invite token for the Click and print it (the inviter is A, already an admin).
    static func runInvite(clickID: ClickID) async {
        do {
            let token = try await Backend.api.createInvite(clickID: clickID, expiry: nil,
                                                           inviterNameCiphertextBase64: nil)
            print("[TwoAccountProbe] INVITE TOKEN: \(token)")
        } catch {
            print("[TwoAccountProbe] createInvite FAILED: \(error)")
        }
    }

    /// B-side: bootstrap + publish B's identity, then join the Click with the token. Prints B's id.
    static func runJoinAsB(token: String) async {
        do {
            let pub = try Backend.crypto.bootstrap()
            try await Backend.api.createAccount(authRef: "__ui_demo_b__@myclick.dev",
                                                identityPubkeyBase64: pub.base64EncodedString())
            let myID = try await StreamingPublishProbe.myAccountID()
            print("[TwoAccountProbe] B identity published; B accountID=\(myID)")
            let clickID = try await Backend.api.joinClick(inviteToken: token)
            print("[TwoAccountProbe] B JOINED click=\(clickID) (pending admit)")
        } catch {
            print("[TwoAccountProbe] joinAsB FAILED: \(error)")
        }
    }

    /// A-side: distribute the CURRENT group key to B (ECDH wrap to B's published key), then admit B.
    /// Order matters — distribute BEFORE admit so B is never an active-but-keyless member.
    static func runAdmitB(clickID: ClickID, bAccountID: UUID) async {
        do {
            try await Backend.crypto.distributeCurrentGroupKey(toNewMember: bAccountID, inClick: clickID)
            print("[TwoAccountProbe] group key distributed to B \(bAccountID)")
            try await Backend.api.admitMember(clickID: clickID, accountID: bAccountID)
            print("[TwoAccountProbe] B ADMITTED to click \(clickID)")
        } catch {
            print("[TwoAccountProbe] admitB FAILED: \(error)")
        }
    }
}
#endif

struct StreamingUIRoot: View {
    enum Route: Hashable { case publish, stream }
    @State private var route: Route?
    /// Gate the LIVE surface behind sign-in: only mount the view (whose own `.task` fires the first
    /// `list_stream`) once the demo session exists, so the first live fetch carries the right `auth.uid()`.
    /// Mock path starts ready (no sign-in needed), so nothing about the mock flow changes.
    @State private var liveAuthReady: Bool

    // The composition root — one relay client (Mock by default; live Supabase under -StreamingLive) +
    // one local read store for the whole session. `api` is the PROTOCOL type — the views never know which.
    @StateObject private var readState = ReadStateStore()
    private let api: StreamRelayApiClient
    private let isLive: Bool

    /// Blast-radius copy for the first-publish confirm (mock subscriber counts; cosmetic on the live path).
    private let blastRadius: [ClickID: Int]

    /// The publish-probe inputs (the demo Click + the seeded reviewed capture). Non-nil only on the
    /// live real-pocket path with `-StreamingPublishProbe`, so the probe can drive the real publish
    /// byte path after sign-in without the flick gesture.
    private let probeClickID: ClickID?
    private let probeCapture: StreamCapture?

    /// The peer-shell's slide-back-to-camera action (§15). When non-nil the Stream surface's back handle
    /// calls this instead of returning to the dev chooser, so in the shell the right-edge handle crosses
    /// back to the camera room. `nil` keeps the chooser-return behaviour the dev rig uses.
    private let externalStreamBack: (() -> Void)?

    /// `forceLive` is the in-app-entry override: when non-nil it forces the relay seam to LIVE (and the
    /// real-pocket byte source on) regardless of the launch args, so the SAME live composition can be
    /// entered from code. When nil, the launch-arg behaviour is unchanged (`-StreamingLive` etc.).
    init(initial: StreamingUIRig.Surface, forceLive: Bool? = nil, externalStreamBack: (() -> Void)? = nil) {
        self.externalStreamBack = externalStreamBack
        let lapsed = ProcessInfo.processInfo.arguments.contains("-StreamingUILapsed")
        let live = forceLive ?? StreamingUIRig.isLive
        self.isLive = live

        // The mock supplies the stable demo world (Click ids, captures). For the live path we reuse the
        // SAME world shape but point the relay at staging; the Click/person ids are overridable via the
        // StreamingLiveConfig launch args so the demo can target the real seeded `__ui_demo__` scenario.
        let mockTemplate = MockStreamRelayApiClient(entitlement: lapsed ? .lapsed : .active)
        let cfg = StreamingLiveConfig.fromLaunchArgs(fallback: mockTemplate)

        if live {
            // REAL device-crypto path (PROTOCOL.md §11.3): under -StreamingLiveRealPocket, seed + list a
            // real reviewed pocket capture and hand the live client its crypto deps (Backend.crypto, the
            // real pocket store, an identity captureToPocketID resolver, and a distributeByPerson provider
            // that clears the demo subject). Without that arg the client runs the metadata-only stub (logged).
            let realClickID = cfg.clicks.first?.id ?? UUID()
            let demoPersonID = cfg.captureSubjects.values.first?.first
            // SEED ONLY UNDER THE EXPLICIT DEV LAUNCH ARG (fix, build 958). `StreamingLiveRealPocket.make`
            // WRITES a fake "Demo Subject" capture into the REAL device pocket when it's empty — that is a dev
            // publish-probe source for the camera-less sim, NOT something the real in-app Stream should ever do.
            // The old `forceLive == true` clause ran it on every in-app Stream open, so deleting the artifact and
            // reopening the Stream RESEEDED it ("test code generating in real time"). The real ring publishes
            // from the camera's Light Table flick, never from a Stream-seeded pocket, so the in-app Stream needs
            // NO local pocket source — receive reads the real relay. Gate the seed strictly on the launch arg.
            let realPocketActive = StreamingLiveRealPocket.isActive
            let realPocket = realPocketActive
                ? StreamingLiveRealPocket.make(clickID: realClickID, personID: demoPersonID)
                : nil

            if let realPocket {
                // Real captures from the pocket; their ids ARE pocket ids (identity resolver). Each capture
                // already carries its per-Click subjects on `subjectPersonIDsByClick` (the publish source).
                let cleared = realPocket.clearedSubjects
                self.api = SupabaseStreamRelayApiClient(
                    clickWorld: cfg.clicks,
                    captureWorld: realPocket.captures,
                    currentGroupKeyVersionID: { clickID in await cfg.groupKeyVersionID(clickID) },
                    crypto: Backend.crypto,
                    pocket: realPocket.store,
                    captureToPocketID: { $0 },   // StreamCapture.id == pocket id
                    distributeByPerson: { _ in Dictionary(uniqueKeysWithValues: cleared.map { ($0, true) }) })
                // Publish-probe inputs: the demo Click + the first seeded reviewed capture, so the probe
                // can drive the real publish byte path after sign-in (the sim can't drive the flick).
                self.probeClickID = realClickID
                self.probeCapture = realPocket.captures.first
            } else {
                // In-app live path WITHOUT a seeded pocket (the real ring). Still hand the client `crypto`
                // (Backend.crypto) — it is REQUIRED for the account-driven `subscribedClicks()` (which reads the
                // user's real streaming Clicks + decrypts their names) AND for the receive/outbound DECRYPT. The
                // ONLY thing dropped vs the realPocket branch is the seeded publish SOURCE (`pocket` /
                // `captureWorld`), so no fake "Demo Subject" is written to the device pocket. (Build 958 removed
                // the seed but accidentally dropped crypto too, since crypto was only passed in the realPocket
                // branch — that emptied the Stream by sending `subscribedClicks` down its mock fallback.)
                // The config's captures carry their own per-Click subjects (`subjectPersonIDsByClick`).
                self.api = SupabaseStreamRelayApiClient(
                    clickWorld: cfg.clicks,
                    captureWorld: cfg.captures,
                    currentGroupKeyVersionID: { clickID in await cfg.groupKeyVersionID(clickID) },
                    crypto: Backend.crypto)
                self.probeClickID = nil
                self.probeCapture = nil
            }
            self.blastRadius = [:]
        } else {
            self.api = mockTemplate
            self.blastRadius = [mockTemplate.familyID: 4, mockTemplate.class3BID: 22, mockTemplate.swimSquadID: 9]
            self.probeClickID = nil
            self.probeCapture = nil
        }

        // The live path with demo creds must wait for sign-in before the surface fetches; everything
        // else (mock, or live without creds) is ready immediately.
        let hasDemoCreds = ProcessInfo.processInfo.arguments.contains("-StreamingLiveEmail")
        _liveAuthReady = State(initialValue: !(live && hasDemoCreds))

        switch initial {
        case .publish: _route = State(initialValue: .publish)
        case .stream: _route = State(initialValue: .stream)
        case .chooser: _route = State(initialValue: nil)
        }
    }

    var body: some View {
        ZStack {
            StreamingTheme.Palette.bg.ignoresSafeArea()
            if !liveAuthReady {
                liveSigningIn
            } else {
                switch route {
                case .publish:
                    PublishView(api: api, blastRadius: blastRadius, onBack: { route = nil })
                        .transition(.move(edge: .trailing))
                case .stream:
                    // In the peer-shell the Stream's back handle slides the shell to the camera; in the dev
                    // rig (no externalStreamBack) it returns to the chooser. The slide animation itself is
                    // owned by the shell — here we just invoke the right action.
                    StreamViewHosting(api: api, readState: readState, onBack: {
                        if let externalStreamBack { externalStreamBack() } else { route = nil }
                    })
                        .transition(.move(edge: .trailing))
                        // AF71 — the spine-handle tuner mounts as a SIBLING OVERLAY above the Stream, never
                        // inside it, for the same reason AF69's glaze tuner does: sliders placed inside the
                        // surface get eaten by that surface's own gestures (here the spine's track-tap and the
                        // feed's scroll), and the panel must hit-test first to be draggable at all.
                        //
                        // PLACEMENT: BOTTOM-aligned, and that is load-bearing. The spine is the RIGHT-hand
                        // gutter running the FULL height of the feed, so there is no top/bottom slice that
                        // clears it the way AF69's top-inset clears its band. Bottom-leading keeps the panel
                        // off the spine's own column (the panel stops short of the gutter) while leaving the
                        // whole right edge — thumb, marks, track — grabbable and visible.
                        .overlay(alignment: .bottom) {
                            if SpineHandleTunerPanel.isActive { SpineHandleTunerPanel() }
                        }
                case nil:
                    chooser
                }
            }
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.25), value: route)
        .task {
            await signInLiveDemoIfNeeded()
            #if DEBUG
            let clickID = probeClickID ?? StreamingTwoAccountProbe.clickIDFromArgs()
            // Publish probe (sim can't drive the flick): after sign-in, seal+upload+publish the seeded
            // reviewed capture via the SAME real path the gesture would, so the Stream lists a real blob.
            if StreamingPublishProbe.isActive, let cid = probeClickID, let cap = probeCapture {
                await StreamingPublishProbe.run(api: api, clickID: cid, capture: cap)
            }
            // Stage-2 probes (two-account A→B), dispatched by launch arg.
            if let cid = clickID, StreamingTwoAccountProbe.inviteActive {
                await StreamingTwoAccountProbe.runInvite(clickID: cid)
            }
            if let token = StreamingTwoAccountProbe.joinTokenFromArgs() {
                await StreamingTwoAccountProbe.runJoinAsB(token: token)
            }
            if let cid = clickID, let b = StreamingTwoAccountProbe.admitBAccountFromArgs() {
                await StreamingTwoAccountProbe.runAdmitB(clickID: cid, bAccountID: b)
            }
            #endif
            liveAuthReady = true   // mount the surface only now (live+creds path); no-op otherwise
        }
    }

    private var liveSigningIn: some View {
        VStack(spacing: 12) {
            ProgressView().tint(StreamingTheme.Palette.inkDim)
            Text("Signing in to staging…")
                .font(.system(size: 13))
                .foregroundStyle(StreamingTheme.Palette.inkFaint)
        }
        .accessibilityIdentifier("streaming-live-signing-in")
    }

    /// Dev-only: when the live relay is selected AND demo credentials were passed as launch args, sign
    /// the app's ONE Supabase session in as the demo account so the live RPCs carry `auth.uid()`.
    ///   -StreamingLiveEmail <email>  -StreamingLivePassword <pass>
    ///
    /// This is the ONE place a password sign-in survives, and only inside a `#if DEBUG` dev rig driven
    /// by launch args. The product auth surface is passwordless (ADR-0017: passkey primary, magic-link
    /// recovery), so this calls the raw Supabase client's GoTrue password sign-in DIRECTLY rather than
    /// through `AuthService` — the app's auth surface no longer exposes a password method, by design.
    /// The rig needs a SYNCHRONOUS headless sign-in, which neither a passkey (needs the OS UI / Face ID)
    /// nor a magic link (needs an email round-trip) can provide, so a launch-arg password is the only
    /// option for this automated probe. It never appears in any user-facing path.
    ///
    /// DETERMINISTIC for the rig: if the app already holds a session for a DIFFERENT account (a stale
    /// `.dev`-keychain session from prior dev work), we must NOT early-return on it — that would point the
    /// live RPCs at the wrong `auth.uid()` and the demo Click's gate would deny everything. So when demo
    /// creds are supplied we sign OUT first, then sign in as the demo account. The sign-in is fail-loud in
    /// the dev console (it is the whole point of the live rig — a silent auth failure must be visible).
    private func signInLiveDemoIfNeeded() async {
        guard isLive else { return }
        func arg(_ name: String) -> String? {
            let a = ProcessInfo.processInfo.arguments
            guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
            return a[i + 1]
        }
        guard let email = arg("-StreamingLiveEmail"), let pass = arg("-StreamingLivePassword") else { return }
        // Clear any pre-existing (possibly other-account) session so we deterministically land as the demo.
        if await Backend.auth.isSignedIn() { try? await Backend.auth.signOut() }
        do {
            // Raw GoTrue password sign-in (dev rig only) — see the doc above. Not exposed on AuthService.
            try await Backend.client.auth.signIn(email: email, password: pass)
            print("[StreamingUIRig] live demo signed in as \(email)")
        } catch {
            print("[StreamingUIRig] live demo sign-in FAILED: \(error)")
        }
    }

    private var chooser: some View {
        VStack(spacing: 28) {
            Spacer()
            VStack(spacing: 6) {
                Text("myClick Streaming")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(StreamingTheme.Palette.ink)
                Text(isLive
                     ? "Production UI · LIVE Supabase staging relay · bytes stubbed"
                     : "Production UI · mock relay · swappable api seam")
                    .font(.system(size: 13))
                    .foregroundStyle(StreamingTheme.Palette.inkFaint)
                    .multilineTextAlignment(.center)
                if isLive {
                    Text("control plane = real RPCs + edge function · crypto pipeline pending")
                        .font(.system(size: 11))
                        .foregroundStyle(StreamingTheme.Palette.inkFaint)
                        .multilineTextAlignment(.center)
                }
            }
            VStack(spacing: 14) {
                chooserButton(
                    title: "Publish — Light Table",
                    sub: "One photo, page sideways, destination bands, flick down to publish",
                    accessibility: "streaming-open-publish"
                ) { route = .publish }
                chooserButton(
                    title: "Stream — receive",
                    sub: "Vertical feed, coverage-heatmap spine, pinch ladder, Action toolbar",
                    accessibility: "streaming-open-stream"
                ) { route = .stream }
            }
            .padding(.horizontal, 22)
            Spacer()
            Text("Dev-gated · production architecture · Mock relay behind StreamRelayApiClient")
                .font(.system(size: 11))
                .foregroundStyle(StreamingTheme.Palette.inkFaint)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.bottom, 14)
        }
    }

    private func chooserButton(title: String, sub: String, accessibility: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(StreamingTheme.Palette.ink)
                Text(sub)
                    .font(.system(size: 12))
                    .foregroundStyle(StreamingTheme.Palette.inkDim)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(StreamingTheme.Palette.panel)
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(StreamingTheme.Palette.hairline, lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibility)
    }
}

// MARK: - SpineHandleTunerPanel — AF71's on-screen variant flipper for the scrubber handle

/// Five live sliders bound straight to `SpineHandleTuning.shared`, which the REAL `ScrubberHandle` reads — so a
/// drag re-renders the real thumb, in the real spine, at the new feel immediately. The readouts are the POINT:
/// they are the values Carl reports back, which then become `SpineHandleTuning`'s defaults (and so the shipped
/// values). Exactly AF69's `GlazeTunerPanel` pattern, on the other surface.
///
/// WHY A SECOND RIG AND NOT AF69's. AF69's tuner rides `LightTableReproHarness`, which hosts `LightTableView`.
/// The spine is not in that surface and cannot be reached from it — `TimelineSpine` is mounted from `StreamView`
/// alone. Mounting a spine inside the Light Table harness to co-locate the sliders would be staging a control in
/// a surface it does not live in, against a fake model; the honest move is to hang this panel on the rig that
/// ALREADY mounts the real Stream (`-StreamingUIStream`, mock relay, camera-less sim). Both rigs are sim rigs and
/// run side by side in two simulators, so the two feel calls still settle in ONE sitting with no device
/// round-trip — which was the point of folding them together.
///
/// RANGES are deliberately wider than the shipped values in both directions: every one of these is a direction
/// Carl has settled but an amount he has not, so each slider has to be able to overshoot the default and come
/// back. WIDTH stops at 46 — `Metrics.spineWidth`, the gutter — because past that the spine's `.clipped()` eats
/// the thumb's edges and the slider would be lying about what it set.
struct SpineHandleTunerPanel: View {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-StreamSpineHandleRepro") }

    @ObservedObject private var tuning = SpineHandleTuning.shared

    /// The five shipped defaults, formatted from the constants themselves so the header cannot go stale.
    private static var shippedSummary: String {
        String(format: "%.0f / %.2f / %.1f / %.2f / %.2f",
               SpineHandleTuning.defaultWidth, SpineHandleTuning.defaultFill, SpineHandleTuning.defaultRim,
               SpineHandleTuning.defaultGloss, SpineHandleTuning.defaultShadow)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            sliderRow(label: "WIDTH", readout: String(format: "%.0f", tuning.width)) {
                Slider(value: $tuning.width, in: 20...46)
                    .accessibilityIdentifier("spine-handle-tuner-width")
            }
            sliderRow(label: "FILL", readout: String(format: "%.2f", tuning.fill)) {
                Slider(value: $tuning.fill, in: 0...1)
                    .accessibilityIdentifier("spine-handle-tuner-fill")
            }
            sliderRow(label: "RIM", readout: String(format: "%.1f", tuning.rim)) {
                Slider(value: $tuning.rim, in: 0...4)
                    .accessibilityIdentifier("spine-handle-tuner-rim")
            }
            sliderRow(label: "GLOSS", readout: String(format: "%.2f", tuning.gloss)) {
                Slider(value: $tuning.gloss, in: 0...1)
                    .accessibilityIdentifier("spine-handle-tuner-gloss")
            }
            sliderRow(label: "SHADOW", readout: String(format: "%.2f", tuning.shadow)) {
                Slider(value: $tuning.shadow, in: 0...1)
                    .accessibilityIdentifier("spine-handle-tuner-shadow")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Color.white.opacity(0.18), lineWidth: 1))
        // Leading-heavy padding: the panel stops short of the RIGHT edge so the spine's gutter (the thing being
        // judged) stays uncovered and grabbable.
        .padding(.leading, 16)
        .padding(.trailing, StreamingTheme.Metrics.spineWidth + 12)
        .padding(.bottom, 12)
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("spine-handle-tuner-panel")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("HANDLE")
                .font(.system(size: 10, weight: .bold)).tracking(1.2)
                .foregroundStyle(.white.opacity(0.8))
            Spacer(minLength: 0)
            // DERIVED, never typed: a header that restates the defaults as literals is exactly the drift that
            // made "Reset to default (2.0)" reset to 4.0 (AF73). Move a `default*` static and this line follows.
            Text("\(Self.shippedSummary) = shipped")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
        }
    }

    /// Extracted so each row type-checks as its own expression — the house rule for this surface.
    @ViewBuilder
    private func sliderRow<S: View>(label: String, readout: String,
                                    @ViewBuilder slider: () -> S) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 46, alignment: .leading)
            slider()
            Text(readout)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 34, alignment: .trailing)
        }
    }
}
#endif
