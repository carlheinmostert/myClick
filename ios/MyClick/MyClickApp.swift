import SwiftUI
import UIKit
import os
import RecognitionKit
import UserNotifications
import NotificationCryptoKit

// MARK: - AppDelegate — the supported-orientation seam (#F19)
//
// SwiftUI's `App` has no orientation-mask hook, so a thin UIKit AppDelegate is adopted purely to answer iOS's
// per-frame `supportedInterfaceOrientationsFor` query from the shared `OrientationGate`. It now also owns the
// small APNs handoff points SwiftUI does not expose: device-token callbacks, foreground presentation,
// and notification-tap routing.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Reap owned temp files a crash / force-quit orphaned in the last run: decrypted Light Table
        // playback temps, Mode B's claimed Files-picker copies, the video render worker's staged movies
        // (including the decrypted UNOBSCURED original a jetsam mid-render would otherwise strand), and
        // the pocket's develop temps (each writer's own eager delete is the primary mechanism; this is
        // the backstop for all of them). Dispatched off the main thread, so it never stalls launch.
        // Deliberately the FIRST app-owned work here: it is dispatched before the main run loop can
        // execute the viewfinder's launch drain (the one launch-time render trigger) or mount any surface
        // that mints a temp — that ordering, plus the sweep's own minimum age (which alone protects an
        // in-flight render started after launch), is what makes reaping a LIVE file impossible.
        // See `LightTablePlaybackTemp`.
        LightTablePlaybackTemp.sweepAtLaunch()
        // ONE-TIME (per install) historical cleanup (AN8): pre-AN3/OCD60 installs read Files-import
        // `asCopy: true` copies without ever deleting them, stranding CLEARTEXT picked originals in an
        // OS-created tmp SUBDIRECTORY the per-launch reaper above cannot reach (it enumerates only the tmp
        // root, and only our own prefixes). This one-shot, age-gated subdir sweep heals those strays. A
        // persisted stamp makes it run exactly once; dispatched off the main thread like the reaper above.
        // See `HistoricalImportTempSweep`.
        HistoricalImportTempSweep.sweepAtLaunch()
        LiveActivityBrandIconCache.syncFromMainAppBundle()
        Task { @MainActor in
            _ = StreamLiveActivityManager.shared
        }
        return true
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationGate.shared.mask
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await AppNotificationRegistrar.shared.handleDeviceToken(deviceToken) }
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in AppNotificationRegistrar.shared.handleRegistrationFailure(error) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let userInfo = notification.request.content.userInfo
        if let poke = StreamPokePayload(userInfo: userInfo) {
            StreamPokePrefetcher.schedulePrefetch(userInfo: userInfo)
            StreamLiveActivityManager.shared.recordStreamPokeMetadata(poke)
            await StreamLiveActivityManager.shared.handleStreamPoke(poke)
            await MainActor.run {
                NotificationCenter.default.post(name: .streamPokeReceived, object: poke)
            }
        }
        if ApprovalDeepLink.parse(userInfo: userInfo) != nil || StreamDeepLink.parse(userInfo: userInfo) != nil {
            return [.banner, .list, .sound]
        }
        return []
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        Task {
            let result = await StreamPokePrefetcher.handleRemoteNotification(userInfo: userInfo)
            if let poke = StreamPokePayload(userInfo: userInfo) {
                StreamLiveActivityManager.shared.recordStreamPokeMetadata(poke)
                await StreamLiveActivityManager.shared.handleStreamPoke(poke)
            }
            completionHandler(result)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let userInfo = response.notification.request.content.userInfo
        if let route = ApprovalDeepLink.parse(userInfo: userInfo) {
            await MainActor.run {
                NotificationCenter.default.post(name: .approvalDeepLinkReceived, object: route)
            }
            return
        }
        if StreamPokePayload(userInfo: userInfo) != nil {
            _ = await StreamPokePrefetcher.prefetchFromPush(userInfo: userInfo)
        }
        if let route = StreamDeepLink.parse(userInfo: userInfo) {
            await MainActor.run {
                NotificationCenter.default.post(name: .streamDeepLinkReceived, object: route)
            }
        }
    }
}

@main
struct MyClickApp: App {
    /// The UIKit orientation seam (#F19). Adopted only so `AppDelegate` can answer iOS's supported-orientation
    /// query from `OrientationGate` — SwiftUI's `App` has no equivalent hook.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// The single owner of the device's local roster (Phase 1 of the central RosterAuthority). Constructed
    /// ONCE at the app root and injected over the whole nav stack as `.environmentObject(roster)`. Its
    /// owned `RosterStore` is handed to `ViewfinderModel` (below), so recognition reads the IDENTICAL store
    /// object — recognition stays byte-identical; the authority just adds a publisher + the #473 server
    /// rehydrate on top.
    @StateObject private var roster: RosterAuthority
    @StateObject private var viewfinder: ViewfinderModel
    @StateObject private var settings = AppSettings()
    /// Long-lived Stream composition (notification accumulation) — owned at app scope so the icon badge
    /// can read inbound unseen alongside social + Light Table counts. Injected into RingNavShell.
    @StateObject private var streamHolder = StreamHolder()
    /// App lifecycle, watched so the app-icon badge is set when myClick goes to the BACKGROUND and refreshed
    /// when it comes back (#362a). The badge is the one cue a backgrounded app can still show; here it is a
    /// purely LOCAL set — no push, no server (push is v2). The viewfinder watches scenePhase separately for
    /// its own roster refresh; this is an independent observation on the App scene.
    @Environment(\.scenePhase) private var scenePhase
    /// A50 — the privacy cover. True from the moment the app resigns active until it becomes active again,
    /// which is the window iOS photographs the screen in to make the app-switcher card. That card is written
    /// to disk outside our encryption, in a cache we do not control, so whatever is on the glass when the user
    /// swipes up persists there.
    ///
    /// This mattered nothing until the rendering tile started showing the raw frame during Pass 1 (A50): before
    /// that no surface in the product ever put an unobscured face on screen — not the viewfinder, which shows
    /// the obscured frame, not the strip, not the loupe — so there was nothing for the snapshot to take. It is
    /// raised for the WHOLE app rather than only over a render, on Carl's call: a conditional privacy guard is
    /// the kind that fails open the day someone adds a third surface and does not think to register it.
    ///
    /// Driven by the UIKit notifications rather than `scenePhase` deliberately. `willResignActive` is the hook
    /// UIKit apps have always used for this and it fires before the snapshot is taken; a SwiftUI phase change
    /// can land a frame later, and one frame is the whole race.
    @State private var privacyCoverUp = false
    /// The app-level mirror of the server-blind owed-approval counts, used ONLY to compute the app-icon
    /// badge total on background (#362a). It is loaded just before each badge write so the number is current.
    /// The viewfinder holds its OWN `ActionableCountsModel` for the in-app My Clicks badges; this separate
    /// instance keeps the background-badge path self-contained at the App scene and never reaches into the
    /// view's copy. Social-only here; the Light Table count is read live from `viewfinder.onTableCount`.
    @StateObject private var badgeCounts = ActionableCountsModel()
    // The view-facing mirror of the auth session. Injected into the nav stack so the
    // Settings -> Account view binds to it, and poked by `onOpenURL` (below) after the
    // magic-link callback so that view flips to signed-in once the round-trip lands.
    // Constructed in `init()` so its sign-in roster-rehydrate seam can bind to the shared
    // `RosterAuthority` (Phase 1 #473 heal).
    @StateObject private var session: AuthSessionModel
    /// The app-level online/offline state machine (Feature K14 — Offline Mode). Owns the single
    /// `mode` the top My Clicks button indicator and the publish/stream gate branch on. Constructed in
    /// `init()` so its re-engage runner can drive the shared session + viewfinder, and injected over
    /// the whole nav stack. See docs/engineering/offline-mode-design.md.
    @StateObject private var connectivity: ConnectivityModel

    #if MYCLICK_ACCOUNT_SWITCHER
    // DEBUG-only multi-account switcher: holds N signed-in accounts on one phone so the two-user Clicks
    // flow can be tested on a single device. Genuinely compiled OUT of the Release / App Store build via
    // the dedicated DEBUG-only `MYCLICK_ACCOUNT_SWITCHER` condition (ADR-0047) — NOT `MYCLICK_DEVELOPER`,
    // because it changes auth + deep-link behaviour and must not ship. The onOpenURL add-account branch
    // below is the only production-path change, and it too is gated, so the Release onOpenURL is
    // byte-identical to before.
    @StateObject private var accountSwitcher = DevAccountSwitcher()
    #endif

    /// A pending Click-invite token, promoted into the join SHEET. Setting it presents the sheet over
    /// whatever's on screen; cleared when the sheet dismisses. Identifiable so it drives `.sheet(item:)`.
    ///
    /// No longer written directly by the two link handlers. Both now go through `captureInvite(...)`,
    /// which persists to `PendingInviteStore` first and only sets this once the gate is DOWN —
    /// `presentHeldInvite()` is the one place it is populated. A signed-out tapper must not get a sheet
    /// stacked on the gate; they get the gate's invite variant instead.
    @State private var pendingJoin: JoinToken?
    /// A20 — Organisation invitation sheet token (distinct from Click `pendingJoin`).
    @State private var pendingOrganisationInvite: OrganisationInviteToken?
    /// The held invite, mirrored into view state so the GATE can name the inviter while the user is
    /// still signed out ("Kakak invited you"). Distinct from `pendingJoin`, which drives the join
    /// SHEET and is only ever set once the gate is down — a signed-out tapper must meet the gate's
    /// invite variant, not a sheet stacked on top of it asking them to sign in a second time.
    ///
    /// `PendingInviteStore` is the durable source of truth; this is the published copy SwiftUI can
    /// observe. Set on capture, on launch, and whenever the gate raises or falls.
    @State private var heldInvite: PendingInviteStore.PendingInvite?
    /// A39 — the one-shot HANDOVER an Organisation invitation is parked in while the user deliberately
    /// signs out to come back on the invited address, mirrored into view state so the GATE can name the
    /// Organisation they are part-way through joining. Distinct from `pendingOrganisationInvite`, which
    /// drives the SHEET and is only ever set once the gate is down.
    ///
    /// `PendingOrganisationInviteStore` is the durable source of truth and owns the reasoning for why
    /// this ONE slot outlives a sign-out when the ordinary pending slot must not (ADR-0060).
    @State private var heldOrganisationInvite: PendingOrganisationInviteStore.Pending?
    /// Set by approval-required APNs taps or `myclick://approvals/...` URLs. Presented as an
    /// authenticated in-app sheet; the notification itself never carries Approve/Reject actions.
    @State private var pendingApprovalRoute: ApprovalDeepLink?
    /// Set by Stream publish APNs taps or `myclick://stream?click_id=...` URLs. Routed to RingNavShell.
    @State private var pendingStreamRoute: StreamDeepLink?

    #if DEBUG
    /// The TRUE GLASS WIDTH for the `-RingNav` prototype mount, measured at the app ROOT (above the
    /// NavigationStack, with `.ignoresSafeArea()` applied BEFORE the read) and injected into `RingNavShell`.
    /// The shell uses it for ONE thing — parking the Stream / Light Table overlays one screen off each edge.
    /// The camera is the untouched full-screen root and does not depend on it. Measured the SAME way
    /// ViewfinderView captures `deviceScreenSize`. Re-measured on interface-size change (rotation), so it is
    /// correct in BOTH orientations; NOT a one-shot `UIScreen.main.bounds`. 0 until the first root layout.
    @State private var ringNavGlassWidth: CGFloat = 0
    #endif

    /// A one-shot wrapper so a fresh token (even the same value twice) re-presents the sheet. Carries
    /// the LINK-borne Click name + inviter name (server-blind — the inviter chose to tell the invitee
    /// out-of-band; they never touch our server), so the join preview can name both in English. Both
    /// optional: an old token-only link leaves them nil and the preview falls back to its name-free copy.
    private struct JoinToken: Identifiable {
        let id = UUID()
        let value: String
        let clickName: String?
        let inviterName: String?
    }

    private struct OrganisationInviteToken: Identifiable {
        let id = UUID()
        let value: String
    }

    /// Construct the authority FIRST, then build the viewfinder over its owned store, so recognition and
    /// the roster publisher share ONE `RosterStore` object (recognition stays byte-identical). The two are
    /// `@StateObject`s, so each is wrapped exactly once here — SwiftUI then owns their lifecycle as usual.
    init() {
        // PRE-AVAILABILITY, AND FIRST (ADR-0005, PROTOCOL §8.4). Before any camera, Light Table, Stream, or
        // notification media surface can exist, drive the capture-scratch journal to empty: any record still
        // outstanding means an interrupted capture left an UNOBSCURED movie on disk, and the only correct
        // response is to destroy it and prove the path absent. It also sweeps the scratch directory for
        // unjournaled clear files, which is exactly the shape every install predating this journal is in.
        //
        // Synchronous, in `init`, deliberately: §8.4 requires reconciliation to complete before media
        // processing becomes available, and a `.task` races the camera view's own construction. The work is a
        // handful of tiny file operations on the healthy path (an empty journal is two `stat`s), so this costs
        // nothing measurable at launch.
        //
        // FAIL-LOUD, AND NOW FAIL-CLOSED ON THE FRAME-INACCESSIBLE PIPELINES (AN5 / OCD61). A throw means we
        // could not prove the scratch directory is clear, so an unobscured video/Live original may still be
        // on disk. §8.4's remedy is to block media surfaces on that failure; the DECIDED posture (Carl,
        // 2026-07-22) is NOT a full block — it pauses only Video + Live (the OS-owned / frame-inaccessible
        // pipelines that write that scratch movie) and keeps STILLS available (a still never touches the
        // scratch directory), behind a loud banner with Retry + a rare journal reset. The verdict is threaded
        // into `ViewfinderModel` below as the launch state of its media gate; the record survives regardless,
        // so the next launch (or the banner's Retry) re-attempts reconciliation.
        var reconcileBlockedAtLaunch = false
        do {
            try CaptureScratchJournal.shared.reconcile()
        } catch {
            reconcileBlockedAtLaunch = true
            Logger(subsystem: "camera.myclick", category: "CaptureScratchJournal").fault(
                "launch reconciliation could NOT prove the capture scratch directory is clear — an unobscured movie may still be on disk; Video + Live are PAUSED (stills stay available) until Retry succeeds, and the record is kept for the next launch: \(String(describing: error), privacy: .public)")
        }
        let authority = RosterAuthority.production()
        _roster = StateObject(wrappedValue: authority)
        // OFFLINE HARDENING (2026-07-08): the review/Light Table roster-member source reads the
        // AUTHORITY's published people — the local roster PLUS the cloud-only rows (people enrolled from
        // another device) that the server heal publishes online and `hydrateCloudPersonsFromSnapshot`
        // restores offline — so the "Who is this?" picker and the FaceIdentityHydration name→id heal can
        // confirm cloud persons without connectivity. `assumeIsolated` is sound: every consumer
        // (`ReviewQueue`, `LightTableSession`) is @MainActor and calls the provider from main-actor code.
        let viewfinderModel = ViewfinderModel(
            store: authority.store,
            rosterMembers: {
                MainActor.assumeIsolated { authority.people.map { (id: $0.id, name: $0.name) } }
            },
            // AN5 / OCD61: seed the launch-reconcile media gate from the reconcile verdict above. Video + Live
            // start paused iff §8.4 could not prove the scratch directory clear; the model holds the SAME
            // `.shared` journal, so the banner's Retry / Reset act on the exact instance reconciled here.
            reconcileBlockedAtLaunch: reconcileBlockedAtLaunch)
        _viewfinder = StateObject(wrappedValue: viewfinderModel)

        // Offline Mode (K14): the connectivity model's re-engage runner drives the SAME idempotent
        // reconnect path the app uses everywhere — provision, refresh the camera roster, sync the hub.
        // It reads the session lazily (constructed just below) so a tap re-runs the live flow. Returns
        // true when we genuinely came back online.
        let connectivityModel = ConnectivityModel()
        _connectivity = StateObject(wrappedValue: connectivityModel)

        // Wire the auth session's sign-in roster-rehydrate seam to the shared authority, so a sign-in heals
        // the local roster from the server (#473) on the SAME object the rest of the app reads. Its
        // offline seam engages offline mode (over the blocking gate) whenever a usable last-known cache
        // exists — a persisted Clicks-hub snapshot OR a non-empty local recognition roster.
        let sessionModel = AuthSessionModel(
            // THE FIX (roster cloud back-fill): hand the back-fill the SHARED store the app enrols
            // into — `authority.store`, the exact object recognition and every roster surface read.
            // There was no injection here at all before, so the back-fill fell through to a default
            // that built a FRESH `RosterStore.production()` over the bare `roster.json` — a DIFFERENT
            // store from the one enrolment writes to (the DEBUG account switcher re-points the shared
            // one at a per-account file). It read an empty roster, hit its `isEmpty` guard, and
            // silently migrated nobody. That is why people enrolled before cloud storage of Clicks
            // shipped never reached the cloud. This is the local → server push; `rehydrateRoster` just
            // below is the server → local pull. Both now run against the same one store.
            backfill: RosterCloudBackfill(roster: authority.store),
            rehydrateRoster: { [authority] accountID in
                await authority.rehydrateFromServerIfNeeded(accountID: accountID)
            },
            engageOfflineIfPossible: { [authority] in
                // "Last known set of Click data" = a non-empty local recognition roster. This is the
                // synchronous, reliable signal that we have something to run the camera on offline (the
                // Clicks-hub snapshot is also hydrated at launch, but the roster is what recognition reads).
                // No cache at all → return false and fall through to the loud tap-to-retry gate.
                guard !authority.store.all().isEmpty else { return false }
                connectivityModel.engageOffline()
                return true
            },
            // Cold-restore fast path: same cache signal as offline mode, but READ-ONLY — opens the
            // camera from local keys + roster without flipping connectivity to offline while
            // `create_account` / recovery finish.
            hasLocalCaptureCache: { [authority] in
                !authority.store.all().isEmpty
            },
            // The symmetric EXIT: sign-out re-arms the gate (`raiseGate()`), and an offline mode left
            // engaged across that would keep the offline indicator + publish/stream block armed behind
            // a gate that has no user — and would stand as a live instruction to dismiss the gate again
            // the next time anything re-enters `refreshAndProvision`. See `AuthSessionModel.disengageOffline`.
            disengageOffline: { connectivityModel.disengageOfflineForSignOut() })
        _session = StateObject(wrappedValue: sessionModel)

        // The re-engage runner is set after both models exist so it can drive them. The MANUAL
        // reconnect (top-button "Try to reconnect" / banner "Try again") and the AUTOMATIC one
        // (foreground scenePhase, below) run the IDENTICAL routine — `performReconnect` — so the two
        // can never diverge. See `performReconnect` for why the online verdict is the hub-sync
        // freshness (`!isStale`), not `accountID != nil`.
        connectivityModel.setReengage { [weak sessionModel, weak viewfinderModel, weak authority] in
            guard let sessionModel, let viewfinderModel, let authority else { return false }
            return await MyClickApp.performReconnect(session: sessionModel, viewfinder: viewfinderModel,
                                                     roster: authority)
        }
    }

    /// Take delivery of an invite link — from either the `myclick://join?code=…` custom scheme or the
    /// `https://myclick.camera/join?code=…` universal link. Both routes land here so there is ONE
    /// capture behaviour rather than two that can drift.
    ///
    /// Two things happen, in this order:
    ///
    ///   1. **Persist it** (`PendingInviteStore`), so it survives the app exit that the sign-in
    ///      round-trip currently forces. This is the whole point: a signed-out newcomer taps an
    ///      invite, gets sent to the gate, leaves for Mail to fetch their sign-in link, and comes
    ///      back — and before this store existed, the invite was simply gone by then.
    ///   2. **Route it**, on the gate. Behind the gate (signed out / restoring) we do NOT present the
    ///      join sheet: `JoinView` would only render its own `.needsSignIn` state with a second Sign
    ///      in control, stacking a sheet on the gate and asking the same question twice. Instead the
    ///      gate itself carries the invite variant, and the sheet waits for `presentHeldInvite()`.
    @MainActor
    private func captureInvite(token: String, clickName: String?, inviterName: String?) {
        PendingInviteStore.store(token: token, clickName: clickName, inviterName: inviterName)
        heldInvite = PendingInviteStore.load()
        guard !session.isGateUp else { return }
        presentHeldInvite()
    }

    /// Promote the held invite into the join sheet. Called once the gate is down — either because the
    /// user just came through it, or because the link was tapped by an already-signed-in user.
    @MainActor
    private func presentHeldInvite() {
        guard let invite = PendingInviteStore.load() else { return }
        heldInvite = invite
        pendingJoin = JoinToken(value: invite.token,
                                clickName: invite.clickName,
                                inviterName: invite.inviterName)
    }

    /// A20 — capture an Organisation invitation link (custom scheme or universal link).
    @MainActor
    private func captureOrganisationInvite(token: String) {
        PendingOrganisationInviteStore.store(token: token)
        heldOrganisationInvite = PendingOrganisationInviteStore.peekHandover()
        guard !session.isGateUp else { return }
        presentHeldOrganisationInvite()
    }

    /// Promote a held Organisation invitation into the sheet, once the gate is down.
    ///
    /// A39 — THE HANDOVER IS CONSUMED HERE, and it is checked FIRST. Somebody who signed out on purpose
    /// to come back on the invited address has, by definition, had their ordinary pending slot cleared
    /// by `raiseGate()`; the handover is the only place their token still exists. Reading it deletes it
    /// (`consumeHandover`), so one sign-out carries one token and a second finds nothing — the bound
    /// that keeps this from becoming a credential that follows the device around. It is re-parked in the
    /// ordinary slot on the way past so the existing dismissal rules apply to it unchanged.
    @MainActor
    private func presentHeldOrganisationInvite() {
        if let carried = PendingOrganisationInviteStore.consumeHandover() {
            PendingOrganisationInviteStore.store(token: carried.token,
                                                 organisationName: carried.organisationName)
        }
        heldOrganisationInvite = nil
        guard let invite = PendingOrganisationInviteStore.load() else { return }
        pendingOrganisationInvite = OrganisationInviteToken(value: invite.token)
    }

    /// A39 — take the user up on the offer to sign out and come back on the invited address.
    ///
    /// An OFFER, never automatic: signing out costs this user a re-authentication and the account they
    /// are on may well be one they want, so nothing here happens without the tap that calls it. The
    /// token is parked in the one-shot handover slot BEFORE the gate goes up, because `raiseGate()`
    /// clears the ordinary slot — that clearing is the invariant, and this is its one named exception
    /// (ADR-0060). Signing back in runs the ordinary passkey flow, so control of the invited address is
    /// PROVEN rather than asserted, and the server's addressee guard is what finally decides.
    @MainActor
    private func switchAccountForOrganisationInvite(token: String, organisationName: String?) {
        PendingOrganisationInviteStore.beginHandover(token: token, organisationName: organisationName)
        pendingOrganisationInvite = nil
        Task { @MainActor in
            try? await Backend.auth.signOut()
            await session.refresh()
            session.raiseGate()
            heldOrganisationInvite = PendingOrganisationInviteStore.peekHandover()
        }
    }

    /// AN6 (PROTOCOL.md §2 / §2.1 / §11.2.1, ADR-0051): resolve + PIN this deployment's `world_id` once, so
    /// the Stream-crypto seal/open paths can bind it synchronously (`WorldResolver.requireCurrent`).
    ///
    /// STAGING ONLY, on purpose. Production (Release) has no `world` row — migration 0091 is unapplied
    /// there — so `get_world_id` raises; a Release build deliberately never resolves and Stream crypto stays
    /// on the legacy constant (see `SupabaseStreamRelayApiClient.streamWorldID`). This is the prod guardrail:
    /// wiring the resolver cannot break the live backend.
    ///
    /// Idempotent when the relay is consistent (the pin is written once, on first bootstrap, and survives
    /// launches). A relay that serves a DIFFERENT world throws `WorldError.changed` — logged, NEVER adopted;
    /// the pin is never silently re-pinned. Called only AFTER provisioning succeeds, because `get_world_id`
    /// requires an authenticated principal.
    @MainActor
    private func resolveDeploymentWorldIfStaging() async {
        #if DEBUG || MYCLICK_STAGING
        do {
            _ = try await Backend.worldResolver.resolve()
        } catch {
            Logger(subsystem: "backend.myclick", category: "World").error(
                "launch world resolve failed: \(String(describing: error), privacy: .public)")
        }
        #endif
    }

    /// The ONE reconnect routine shared by the manual tap-to-reconnect (Offline Mode K14 top-button /
    /// banner) and the automatic foreground path. Extracted so the two CANNOT diverge — the manual
    /// no-op bug was exactly that divergence: the manual path early-returned false whenever
    /// `refreshAndProvision()` threw or silently no-op'd (the `.dismissed`-gate guard return), and it
    /// judged success on `accountID != nil` — which is non-nil even offline (the session id is read
    /// from the LOCAL Supabase session, no network) — so it could never actually flip online, while
    /// the foreground path (which only syncs the hub and checks `!isStale`) eventually did.
    ///
    /// This routine does BOTH pieces of work and takes the RELIABLE verdict:
    ///   1. best-effort `refreshAndProvision()` — a throw is logged loud, NOT fatal to the reconnect
    ///      (we still attempt the hub sync, which is the real "are we back online?" probe);
    ///   2. refresh the camera roster;
    ///   3. `ClicksHubSyncCoordinator.sync()` — the network round-trip that sets `isStale` true on
    ///      failure (and `lastSyncError`, the fail-loud signal the hub renders) or false on success;
    ///   4. online IFF the hub sync came back fresh (`!isStale`) — the SAME criterion the foreground
    ///      path uses. Returns that verdict so `ConnectivityModel.reengage()` flips to `.online` on
    ///      success or stays `.offlineEngaged` (fail loud, never a silent success) on failure;
    ///   5. drive any outstanding server purges for deleted people. This is the app's one
    ///      connectivity-RESTORED signal, and an unconfirmed purge is precisely the thing a connectivity
    ///      loss leaves behind — deleting someone while offline is the ordinary way to create one.
    @MainActor
    static func performReconnect(session: AuthSessionModel, viewfinder: ViewfinderModel,
                                 roster: RosterAuthority) async -> Bool {
        // Best-effort provision. A throw here (still offline / server unreachable) must NOT abort the
        // routine — the hub sync below is the authoritative connectivity probe, and failing here early
        // was the original manual-reconnect no-op. Fail loud (log), then carry on to the real probe.
        do { try await session.refreshAndProvision() }
        catch {
            AuthDiagnostics.log.error("reconnect: provision step failed (continuing to hub sync): \(error.localizedDescription, privacy: .private)")
        }
        await viewfinder.refreshRoster()
        // The authoritative probe: a full bundle refresh from the server. It is fail-soft internally
        // (keeps the last snapshot) and sets `isStale`/`lastSyncError` so the verdict below is honest.
        await ClicksHubSyncCoordinator.shared.sync(accountID: session.accountID)
        // Back on the network → settle any server purge a deleted person is still owed. Fail-soft and a
        // no-op when nothing is pending, so it cannot affect the reconnect verdict below.
        await roster.reconcilePendingPurges()
        // Online IFF the hub sync genuinely reached the server (fresh, not stale). Identical to the
        // foreground path's criterion, so manual and automatic reconnect agree.
        return !ClicksHubSyncCoordinator.shared.isStale
    }

    /// True when a DEBUG rig / probe launch arg is present (any `-…Rig` / `-…Repro` / probe flag). Used to suppress
    /// the sign-in gate over a self-contained test surface. Always false in release (rigs are `#if DEBUG` only and
    /// production is never launched with these args), so the gate is untouched for real users.
    static var debugRigActive: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains { arg in
            arg.hasSuffix("Rig") || arg.hasSuffix("Repro") || arg.hasSuffix("Probe")
                || arg == "-LoupeDiagnostic" || arg == "-LTBandDiag"
        }
        #else
        return false
        #endif
    }

    var body: some Scene {
        WindowGroup {
            rootView
                // Root sign-in gate (#14). While auth restores a saved session (calm "Signing you in"
                // progress) or the user is signed out (the gate proper), this overlay covers the whole
                // app. It is what makes "there is no way past it" structural rather than a promise in
                // copy: a full-bleed overlay with no dismiss affordance, mounted above everything,
                // while the camera underneath is stopped outright (`setSuspendedByAuthGate`, below).
                //
                // The gate dismisses itself the moment provisioning lands (`session.isGateUp` flips
                // false), so the main scene is never blocked once we're in, and a mid-app sign-in from
                // Settings never re-raises it. SIGN-OUT does re-raise it, via `raiseGate()` — the gate
                // is one-way per sign-in seam, not one-way for the app's lifetime.
                .overlay {
                    // A DEBUG-only rig / probe (the `-…Rig` / `-…Repro` / probe launch args) mounts a self-contained
                    // test surface as `rootView` and must NOT sit behind the sign-in gate (rigs render camera-less on
                    // the sim with no auth). Suppress the gate whenever such a launch arg is present; production has
                    // no rig args, so the gate is unchanged for real users.
                    if session.isGateUp && !Self.debugRigActive {
                        // Pass the camera-measured true screen width (402pt on an iPhone 17, NOT the
                        // ~655pt inflated width this `.overlay` inherits from RingNavShell's composited
                        // root) — still load-bearing, and still the thing that keeps the gate on the
                        // real glass. What has changed is only where it gets applied: the gate no
                        // longer mounts a UIKit-backed NavigationStack + `Form` (which inflate to their
                        // host and swallow a `.frame` proposed from above), so `SignInGateContent`
                        // clamps itself directly instead of the clamp having to be re-applied below a
                        // NavigationStack. Removing the thread would still collapse or over-run it.
                        SignInGateOverlay(session: session,
                                          screenWidth: viewfinder.deviceScreenSize.width,
                                          invite: heldInvite,
                                          organisationInvite: heldOrganisationInvite)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: session.isGateUp)
                // A50 — the privacy cover, mounted ABOVE the sign-in gate so nothing in the app can outrank it.
                // No animation: a fade would be photographed halfway through.
                .overlay {
                    if privacyCoverUp {
                        PrivacyCoverOverlay(screenWidth: viewfinder.deviceScreenSize.width)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: UIApplication.willResignActiveNotification)) { _ in
                    privacyCoverUp = true
                }
                .onReceive(NotificationCenter.default.publisher(
                    for: UIApplication.didBecomeActiveNotification)) { _ in
                    privacyCoverUp = false
                }
                // Silence the camera while the gate covers it. See `ViewfinderModel.isSuspendedByAuthGate`
                // for the device evidence (iPhone 12 mini, jetsam `per-process-limit` at 2 GB within
                // seconds of the gate being frontmost) and for why publishing-pause alone was not enough.
                // `initial: true` matters: a cold launch raises the gate with no state change to observe,
                // and that is exactly the case a new user hits.
                .onChange(of: session.isGateUp, initial: true) { _, gateUp in
                    viewfinder.setSuspendedByAuthGate(gateUp)
                }
                // Hand a held invite over to the join sheet the moment the gate comes down, and pick
                // one up on a cold launch that starts already signed in. `initial: true` covers both:
                // the launch evaluation runs before any gate transition exists to observe, which is
                // exactly the path a user takes when they tapped an invite, quit the app during the
                // sign-in round-trip, and relaunched.
                //
                // Raising the gate does the reverse — drop the sheet's copy, so a sign-out cannot
                // leave a previous account's invite sitting in view state. The durable store is
                // cleared by `AuthSessionModel.raiseGate()` on the same transition.
                .onChange(of: session.isGateUp, initial: true) { _, gateUp in
                    if gateUp {
                        pendingJoin = nil
                        pendingOrganisationInvite = nil
                        heldInvite = PendingInviteStore.load()
                        // A39 — the ordinary pending slot has just been cleared by `raiseGate()`, as it
                        // must be. The handover is the separate, user-initiated slot that survives one
                        // sign-out; reading it here is what lets the gate name the Organisation.
                        heldOrganisationInvite = PendingOrganisationInviteStore.peekHandover()
                    } else {
                        presentHeldInvite()
                        presentHeldOrganisationInvite()
                    }
                }
                // Catch the magic-link callback. The OS hands us `myclick://login-callback`
                // (see AuthService.callbackURL + the CFBundleURLTypes scheme in project.yml)
                // when the user taps the link from their email. We exchange it for a session
                // off the main actor; on success the stored session makes subsequent RPCs
                // authenticated and the existing flow proceeds. On failure we fail gracefully
                // — log and carry on, never crash (no exception-driven control flow).
                .onOpenURL { url in
                    // Plan 3 — Click-invite deep-link. A `myclick://join?code=<token>` URL is NOT an
                    // auth callback: route it to the join sheet and return BEFORE the magic-link path
                    // below ever sees it. The existing auth Task is left byte-for-byte unchanged — only
                    // this early guard is added, so the magic-link callback still exchanges as before.
                    if let ctx = InviteLinks.context(from: url) {
                        captureInvite(token: ctx.token,
                                      clickName: ctx.clickName,
                                      inviterName: ctx.inviterName)
                        return
                    }
                    // A20 — Organisation invitation (must not fall through to magic-link exchange).
                    if let org = OrganisationInviteLinks.context(from: url) {
                        captureOrganisationInvite(token: org.token)
                        return
                    }
                    if let approvalRoute = ApprovalDeepLink.parse(url) {
                        pendingApprovalRoute = approvalRoute
                        return
                    }
                    if let streamRoute = StreamDeepLink.parse(url) {
                        pendingStreamRoute = streamRoute
                        return
                    }
                    Task {
                        do {
                            _ = try await Backend.auth.handle(url: url)
                            #if MYCLICK_ACCOUNT_SWITCHER
                            // DEBUG-only add-account branch (gated on MYCLICK_ACCOUNT_SWITCHER, absent in
                            // Release). If the switcher armed an add-account,
                            // this just-landed session is a NEW held account: mint its own suffixed
                            // Keychain tags, re-point the crypto core to them, provision under those
                            // keys, and store it — rather than the normal single-account path below.
                            // `consumePendingAddAccount()` is one-shot, so when NOT adding this is a
                            // plain `false` and the code falls through to the exact production path.
                            if accountSwitcher.consumePendingAddAccount() {
                                await session.refresh()
                                await accountSwitcher.finishAddingAccount(session: session, viewfinder: viewfinder)
                                return
                            }
                            #endif
                            // Success: refresh the published session (flips an open Account
                            // view to signed-in) AND provision the backend account — the
                            // Slice-0 step (mint keys + create_account), idempotent and run
                            // on every sign-in seam. `refreshAndProvision` is @MainActor and
                            // publishes its in-flight/success/failure state to the session
                            // model, which SignInView renders.
                            try await session.refreshAndProvision()
                            // Slice 3 refresh trigger (sign-in): the account is now provisioned with its
                            // active Click + held group key, so re-decrypt the backend roster to bring the
                            // camera's recognition set up to date. Fail-closed — never reads the local roster.
                            await viewfinder.refreshRoster()
                            // AN6: now that the sign-in is provisioned (authenticated principal exists), pin
                            // this deployment's world so Stream seal/open can bind it. Staging-only; no-op on
                            // Release. Idempotent.
                            await resolveDeploymentWorldIfStaging()
                            await AppNotificationRegistrar.shared.ensureRegisteredIfPossible()
                        await NotifKeyCacheRefresher().refresh()
                        if !NotifCache.fileExistsOnDisk() {
                            await NotifKeyCacheRefresher.warmCacheForStreamClicks()
                        }
                        } catch {
                            // Fail loud: the provisioning failure is already published to
                            // `session.provisioning` (mapped to a public message in SignInView);
                            // the handshake/provisioning error is also logged here. Never
                            // swallowed silently, never crashes the app.
                            //
                            // SECURITY: never log `url`. The magic-link callback URL carries the
                            // Supabase access/refresh tokens in its query — logging it would leak
                            // live credentials into the device console, Xcode logs, and crash
                            // reports. Log the error only (the full technical detail goes to the
                            // private auth log via AuthDiagnostics).
                            AuthDiagnostics.log.error("magic-link callback / provisioning failed: \(error.localizedDescription, privacy: .private)")
                        }
                    }
                }
                // Click-invite UNIVERSAL link. A `https://myclick.camera/join?code=…` link opened from
                // Safari is delivered here (as an `NSUserActivity`), NOT to `.onOpenURL` — that path only
                // sees custom schemes. Route it to the SAME join sheet the `myclick://join` branch above
                // uses: parse the link's Click + inviter names (the `&c=` / `&i=` params, server-blind)
                // and set `pendingJoin`, so the "Waiting to join" pending row shows the real Click name
                // rather than the id-stub — exactly as the native deep-link does. Fail-soft: a non-join
                // or malformed web URL parses to nil and is ignored (never crashes, never shows garbage).
                //
                // Both halves of the universal-link association are IN PLACE, so this handler is the
                // live delivery path:
                //   - App side: `applinks:myclick.camera` under `com.apple.developer.associated-domains`
                //     in `ios/project.yml` (next to `webcredentials:myclick.camera`).
                //   - Web side: the apple-app-site-association served at
                //     https://myclick.camera/.well-known/apple-app-site-association — source in
                //     `web/.well-known/apple-app-site-association`, with `web/vercel.json` forcing the
                //     required `Content-Type: application/json`. Its `applinks` details name BOTH the
                //     prod (`camera.myclick.ios`) and Debug (`camera.myclick.ios.dev`) app ids and match
                //     the `/join` path carrying a `code` query param.
                // Testing caveat: iOS resolves the association at install time and caches it in `swcd`.
                // A device that had a build installed BEFORE the AASA went live can hold a stale negative
                // result and keep opening the link in the browser — reinstall the app to force a refetch.
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    guard let url = activity.webpageURL else { return }
                    if let ctx = InviteLinks.context(from: url) {
                        captureInvite(token: ctx.token,
                                      clickName: ctx.clickName,
                                      inviterName: ctx.inviterName)
                        return
                    }
                    if let org = OrganisationInviteLinks.context(from: url) {
                        captureOrganisationInvite(token: org.token)
                    }
                }
                // Restore the persisted auth session AND bootstrap the crypto (identity + vault
                // keys) on COLD LAUNCH, so the signed-in account is fully live app-wide before the
                // user does anything — not only after they open Settings/Sign-in. Without this:
                //   - session.accountID is nil, so enrolment's backend dual-write silently no-ops; and
                //   - CryptoCore is unbootstrapped, so enrolment's vault-key sealing throws
                //     `notBootstrapped` before any embedding is stored (vaultCrypto() requires the
                //     vault key that bootstrap() loads).
                // refreshAndProvision is idempotent (createAccount/createClick are; bootstrap
                // loads-or-mints the keys) and publishes any in-flight/failure state to
                // session.provisioning. Wrapped so a launch-time failure (e.g. offline) is logged,
                // never crashes the app.
                .task {
                    do {
                        #if MYCLICK_ACCOUNT_SWITCHER
                        // BUG 1 (the serious one): before the launch-time provision runs, re-point the
                        // crypto core + local roster at the persisted ACTIVE switcher account. After a
                        // switch the Supabase SDK persists the (suffixed-tag) account as live, but
                        // `Backend.crypto` is built on the BARE/legacy tags — so without this the launch
                        // `refreshAndProvision()` would bootstrap the LEGACY identity key and publish ITS
                        // pubkey AS the live account (`create_account` overwrites identity_public_key),
                        // orphaning every group_key_wrap the account holds (id-stub Click names + empty
                        // recognition roster, failing closed and silent). Re-pointing first makes the
                        // loaded private key match the pubkey the wraps were made to, so the provision
                        // republishes the SAME pubkey (a server-side no-op). A no-op for the single
                        // legacy account, so production is unaffected. It also surfaces a loud diagnostic
                        // (switcher.lastError) on a confirmed device/server pubkey divergence.
                        await accountSwitcher.restoreActiveOnLaunch(session: session, viewfinder: viewfinder)
                        #endif
                        // Root sign-in gate (#14): decide the gate's opening state from the LOCALLY
                        // stored session BEFORE the provision runs — a saved session shows the calm
                        // "Signing you in" progress, no saved session shows the active "Sign in"
                        // prompt. `refreshAndProvision()` then dismisses the gate on success (or
                        // flips it to the loud tap-to-retry state on a restore failure). This is the
                        // ONLY place the gate is opened; a later sign-in from Settings (gate already
                        // dismissed) never re-raises it.
                        #if DEBUG
                        // A-B automated-testing rig (DEBUG builds only): sign in from the minted token hash BEFORE the
                        // launch gate reads the session, so the gate opens as `.restoring` and provisioning dismisses it
                        // the real way.
                        //
                        // DEBUG, not simulator-only (ADR-0053, amended). The rig exists to make DEVICE verification cheap,
                        // and a simulator cannot settle the questions that most need a device: recognition MATCH scores
                        // (the sim has no Neural Engine, so Vision's landmarks pass fails and face embeddings fall back to
                        // the unaligned square-margin crop) and hardware-attested Secure-Enclave keys. Gating the rig to
                        // the simulator therefore locked it out of the exact verification it was built for. The boundary
                        // that actually protects a shipped app is the `#if DEBUG` wrap on this call site AND on every
                        // `Debug/ABRig/` source — none of it compiles into a Release/App Store binary. A rig launch still
                        // requires BOTH `-ABTestAccount` and a `-ABTestTokenHash` minted by a service-role helper against
                        // a `is_test_rig`-flagged account, so an ordinary debug launch is unaffected.
                        if let abConfig = ABTestConfig.fromLaunchArguments() {
                            await ABTestEntry.signInIfPresent(abConfig)
                        }
                        #endif
                        await session.beginLaunchGate()
                        // Offline hub resilience: paint from persisted snapshot before network provisioning
                        // completes so a cold launch without signal still shows Clicks + capture context.
                        if let accountID = await Backend.auth.currentAccountID() {
                            ClicksHubSyncCoordinator.shared.hydrateFromDisk(accountID: accountID)
                            // Offline hardening (2026-07-08): restore cloud-person identity metadata
                            // (id + name, non-biometric) from the same snapshot, so people enrolled from
                            // another device are still listed + confirmable before (or without) the
                            // online roster heal. No-op once the online heal has run for this account.
                            roster.hydrateCloudPersonsFromSnapshot(accountID: accountID)
                        }
                        try await session.refreshAndProvision()
                        // Slice 3 refresh trigger (cold-launch sign-in): once the restored session is
                        // provisioned and the crypto is bootstrapped, re-decrypt the backend roster so the
                        // camera recognises the active Click from launch. Uses cached snapshot when offline.
                        await viewfinder.refreshRoster()
                        #if DEBUG
                        // A-B rig (DEBUG builds only, device included — see the sign-in call site above): the account is
                        // provisioned + crypto bootstrapped + roster refreshed; now do the role's on-device world build
                        // and/or the fixture import through the real pipelines.
                        if let abConfig = ABTestConfig.fromLaunchArguments() {
                            await ABTestEntry.runPostProvision(abConfig, viewfinder: viewfinder, session: session)
                        }
                        #endif
                        // AN6: pin this deployment's world once at cold launch (post-provision, so the
                        // `get_world_id` principal exists) — Stream seal/open bind it synchronously
                        // thereafter. Staging-only; no-op on Release; idempotent across launches.
                        await resolveDeploymentWorldIfStaging()
                        await AppNotificationRegistrar.shared.ensureRegisteredIfPossible()
                        // Hub sync before the NSE cache refresh so group-key wraps are local before we wrap
                        // them for the extension (launch used to refresh first, then sync in background).
                        if let accountID = session.accountID {
                            await ClicksHubSyncCoordinator.shared.sync(accountID: accountID)
                            // Offline Mode (K14): if provisioning + sync succeeded on this launch we are
                            // genuinely online — clear any offline mode a previous launch left set. A no-op
                            // when already online.
                            if !ClicksHubSyncCoordinator.shared.isStale {
                                connectivity.markOnline()
                            }
                            // Finish any SERVER PURGE a deleted person is still owed. Runs here — after
                            // provisioning, so the RPC is authenticated — because a purge that failed at
                            // delete time previously had nothing anywhere to re-attempt it: the person
                            // stayed invisible locally and fully live on the server, still recognised by
                            // the camera, across every relaunch. Fail-soft, and a no-op (no awaits, no
                            // RPCs) in the healthy case where nothing is pending.
                            await roster.reconcilePendingPurges()
                        }
                        await NotifKeyCacheRefresher().refresh()
                        if !NotifCache.fileExistsOnDisk() {
                            await NotifKeyCacheRefresher.warmCacheForStreamClicks()
                        }
                        // Server-blind member name (migration 0027 / design §7 item 3): now that the
                        // account is provisioned and the crypto is bootstrapped, reconcile the account's
                        // stored display name into every Click it is now an ACTIVE member of. This is the
                        // seam that names a freshly-ADMITTED member to their co-members on their next
                        // launch (the admin distributes the key at admission but can't seal the member's
                        // name for them). Idempotent, fail-soft, and a no-op if no name was set.
                        if let accountID = session.accountID {
                            await ProfileNameModel.reconcileMemberName(accountID: accountID)
                            // Server-blind PERSON name backfill (migration 0020): heal any legacy
                            // owned person whose stored name is still UNENCRYPTED (plaintext at rest,
                            // NULL ciphertext) by re-sealing the device's local name under the person's
                            // content key. This is what makes a pre-name-encryption person ("Lauren")
                            // finally show their name in "Recognised people" / the approvals queue (which
                            // show ONLY the decrypted ciphertext), not just the Members list. Per-owner:
                            // it heals only THIS account's own persons (it can't seal another account's).
                            // Idempotent, fail-soft, off the UI — never blocks launch. Detached so a slow
                            // network round-trip doesn't hold the launch task's other awaits.
                            Task.detached {
                                await Backend.enrolmentWriter.backfillLegacyPersonNames(accountID: accountID)
                            }
                        }
                    }
                    catch {
                        AuthDiagnostics.log.error("launch provisioning failed: \(error.localizedDescription, privacy: .private)")
                    }
                }
                // App-icon badge (#362a) — set on BACKGROUND, refreshed on FOREGROUND. The badge total is the
                // actionable count the user owes: social (admits + approvals across admin Clicks) PLUS the
                // Light Table's unresolved-capture count. Local only — no push (push is v2); we just write the
                // app's own icon badge. On entering the background we load the latest social counts then set the
                // badge; on returning to active we re-fetch and refresh it (so it tracks anything that changed).
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background:
                        Task {
                            var bgTask = UIBackgroundTaskIdentifier.invalid
                            bgTask = UIApplication.shared.beginBackgroundTask(withName: "NotifKeyCacheRefresh") {
                                if bgTask != .invalid {
                                    UIApplication.shared.endBackgroundTask(bgTask)
                                    bgTask = .invalid
                                }
                            }
                            await NotifKeyCacheRefresher.awaitRefresh()
                            if !NotifCache.fileExistsOnDisk() {
                                await NotifKeyCacheRefresher.warmCacheForStreamClicks()
                            }
                            await refreshAppIconBadge()
                            if bgTask != .invalid {
                                UIApplication.shared.endBackgroundTask(bgTask)
                                bgTask = .invalid
                            }
                        }
                    case .active:
                        // Coming back: recompute so the badge reflects what the user has since resolved,
                        // reconcile member names into any Click admitted while backgrounded (the admin
                        // distributes the group key at admit, but only this device can seal + write
                        // `set_member_name` — without this, co-members see "Member <id-stub>" until relaunch),
                        // and re-register for APNs if permission was granted while backgrounded.
                        Task {
                            await refreshAppIconBadge()
                            // Offline Mode (K14): if we are offline, run the SAME reconnect routine the
                            // manual tap uses — `connectivity.reengage()` drives `performReconnect`, which
                            // provisions, refreshes the roster, syncs the hub, and flips to `.online` iff the
                            // sync came back fresh. Routing the automatic foreground recovery through the
                            // identical routine is what keeps the two paths from ever diverging again (the
                            // manual no-op bug). When already online we keep the light hub-sync refresh below.
                            if connectivity.isOffline {
                                await connectivity.reengage()
                            }
                            if let accountID = session.accountID {
                                // ADR-0048 §10 — THE LIVENESS STAMP. This is what stops a phone in daily
                                // use from ever being reclaimed out from under itself: the dormancy gate
                                // only opens after the registered key has been silent for the whole
                                // window, and every foreground resets that clock.
                                //
                                // It lives HERE, on plain foreground, rather than beside the crypto it
                                // protects, and that placement is the point. Stamping only when the device
                                // does key work would make a phone that is opened daily but rarely joins a
                                // Click look dormant, and "dormant" is the one signal standing between a
                                // live device and being displaced. Best-effort and deliberately un-awaited
                                // for its result: a failed stamp must never block a foreground, and the
                                // window is generous enough to absorb a missed one.
                                await session.stampIdentityKeyLiveness()
                                await ProfileNameModel.reconcileMemberName(accountID: accountID)
                                if !connectivity.isOffline {
                                    await ClicksHubSyncCoordinator.shared.sync(accountID: accountID)
                                    // Belt-and-braces: a normal-online foreground sync still clears any
                                    // residual offline flag without a tap. `reengage()` already handled the
                                    // offline case above.
                                    if !ClicksHubSyncCoordinator.shared.isStale {
                                        connectivity.markOnline()
                                    }
                                    // Item 3: heal the local → family-Click roster migration here too, not
                                    // only inside the sign-in provision. Cloud storage of Clicks is RECENT,
                                    // so a long-standing local roster can predate it entirely; gating that
                                    // migration on "the user happens to sign in again" is what left people
                                    // enrolled before the feature stranded on-device. This is the honest
                                    // "signed in AND online" seam: the hub sync above just proved we can
                                    // reach the server. Free when nothing changed — the back-fill's own
                                    // settle-stamp short-circuits it without touching the network.
                                    await session.reconcileRosterIfNeeded()
                                }
                                // Finish any outstanding SERVER PURGE for a deleted person. Placed after
                                // the reengage/sync block so a foreground that just restored connectivity
                                // gets its retry on the same pass. Runs whether or not we were offline —
                                // the ordinary failure is a transport blip while online — and is a no-op
                                // when nothing is pending. (`performReconnect` runs it too, for the manual
                                // tap-to-reconnect; a double run is harmless, the RPC is idempotent and
                                // the pending set is empty by then.)
                                await roster.reconcilePendingPurges()
                            }
                            await AppNotificationRegistrar.shared.ensureRegisteredIfPossible()
                        await NotifKeyCacheRefresher().refresh()
                        if !NotifCache.fileExistsOnDisk() {
                            await NotifKeyCacheRefresher.warmCacheForStreamClicks()
                        }
                        }
                    default:
                        break
                    }
                }
                .onChange(of: session.accountID) { _, accountID in
                    if accountID == nil {
                        _ = NotifCache.clear()
                        return
                    }
                    // Do not scheduleRefresh here — accountID is published at the START of
                    // refreshAndProvision(), before crypto bootstrap, and a fire-and-forget refresh
                    // can finish late with zero entries and wipe a good cache. Launch, foreground,
                    // Stream/Click entry, and explicit post-key-change hooks refresh instead.
                    Task {
                        await AppNotificationRegistrar.shared.ensureRegisteredIfPossible()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .approvalDeepLinkReceived)) { note in
                    if let route = note.object as? ApprovalDeepLink {
                        pendingApprovalRoute = route
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .streamDeepLinkReceived)) { note in
                    if let route = note.object as? StreamDeepLink {
                        pendingStreamRoute = route
                    }
                }
                // Plan 3 — present the Click-invite join sheet when a `myclick://join?code=…` link
                // arrives (set by the `onOpenURL` guard above). Attached on the root so it overlays
                // the camera without disturbing the viewfinder's own NavigationStack. The signed-in
                // gate is derived live from the shared session, and the session is injected so the
                // sheet's `.onChange(session.accountID)` reload (and its Sign in sheet) work.
                // Closing the join sheet CONSUMES the held invite. By this point the store has done
                // its job — the invite survived the gate and the sign-in round-trip and was put in
                // front of the user — so keeping it would mean re-presenting a join sheet the user
                // has already read and closed, on every launch, until it aged out. Clearing on
                // DISMISS rather than on presentation is deliberate: it keeps the invite alive if the
                // app is killed while the sheet is still open, which is the one remaining way the
                // "your invite is held until you're done" promise could still be broken.
                .sheet(item: $pendingJoin, onDismiss: {
                    PendingInviteStore.clear()
                    heldInvite = nil
                }) { join in
                    JoinView(model: JoinViewModel(
                        token: join.value,
                        // Link-carried, server-blind names so the preview can say "join <Click>,
                        // invited by <inviter>" without asking the server (which only has the id-stub).
                        clickName: join.clickName,
                        inviterName: join.inviterName,
                        isSignedIn: { session.accountID != nil },
                        // The joiner's own name to seal as the server-blind pending name (§3.3):
                        // the signed-in account's stored "Your name" (or the default "You").
                        displayName: {
                            guard let accountID = session.accountID else { return AccountProvisioner.defaultDisplayName }
                            return AppSettings.storedDisplayName(forAccount: accountID) ?? AccountProvisioner.defaultDisplayName
                        }))
                        .environmentObject(session)
                }
                // Closing CONSUMES the held invitation, exactly as the Click sheet above does. The
                // A39 handover is deliberately NOT cleared here: taking the offer dismisses this sheet
                // on its way to the gate, and clearing on that dismissal would destroy the very token
                // the user just agreed to sign out for.
                .sheet(item: $pendingOrganisationInvite, onDismiss: {
                    PendingOrganisationInviteStore.clear()
                }) { org in
                    OrganisationInviteView(
                        model: OrganisationInviteViewModel(
                            token: org.value,
                            isSignedIn: { session.accountID != nil }),
                        // A39 — the wrong-account offer. Passed as a closure rather than reached
                        // through the environment so the card can HIDE the action wherever it is not
                        // wired (the rig, previews), and can never present a control that dead-ends.
                        // The card hands back the name it PEEKED, which is the only place it is
                        // known — the app root holds a token and nothing else.
                        onSwitchAccount: { name in
                            switchAccountForOrganisationInvite(token: org.value,
                                                               organisationName: name)
                        })
                        .environmentObject(session)
                }
                .sheet(item: $pendingApprovalRoute) { route in
                    if route.isRequesterOutcome {
                        RequestOutcomeNotificationDestinationView(route: route)
                            .environmentObject(session)
                    } else {
                        ApprovalNotificationDestinationView(route: route)
                            .environmentObject(session)
                    }
                }
        }
    }

    @ViewBuilder
    private var rootView: some View {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-TransportRepro") {
                // A59 — both modes of the one transport, side by side, so "the same control" is verifiable.
                TransportReproHarness()
            } else if ProcessInfo.processInfo.arguments.contains("-RenderChromeRepro") {
                // The rendering tile's chrome, mounted the way the strip mounts it, so the progress ring can be
                // LOOKED AT. Two reading-the-code diagnoses were wrong about it; the geometry probe proved the
                // shape is right, which leaves the drawing, and a view is measured with a picture.
                RenderChromeReproHarness()
            } else if ProcessInfo.processInfo.arguments.contains("-LoupeShapeRepro") {
                LoupeShapeReproHarness()
            } else if ProcessInfo.processInfo.arguments.contains("-LoupeChromeRepro") {
                LoupeChromeReproHarness()
            } else if CameraFlipProbe.enabled {
                // The device-truth camera-FLIP probe (issue #153 item 55 REVERT): builds the REAL CameraSession
                // (no SimRig) on the back camera, runs configure+start, waits for the first rear frame, flips to
                // front via switchCamera(), waits for a front frame, then writes a numbers-only JSON to Documents
                // (backGotFrame, frontAttached, frontGotFrame, sessionRunning, swapReason). DEVICE-ONLY — this is
                // how the flip fix gets verified on Carl's phone, since the wedge only ever reproduced on device
                // and the sim has no camera. Gated by `-CameraFlipProbe` and skipped under XCTest.
                CameraFlipProbeHarness()
            } else if CameraRapidFireProbe.enabled {
                // The device-truth RAPID-FIRE probe (capture-queue split + `.speed` quality fix): builds the REAL
                // CameraSession (no SimRig) on the back camera, runs configure+start, waits for the first frame,
                // then fires 8 capturePhoto calls ~120ms apart WHILE counting the live video-data-output frames that
                // keep arriving during the burst, and records each capture's trigger->completion latency. It writes a
                // numbers-only JSON to Documents (capturesRequested/Completed, avg/max latency, videoFramesDuringBurst,
                // burstDurationMs, sessionRunning). DEVICE-ONLY — this is how the freeze fix gets verified on Carl's
                // phone, since the jam only ever reproduced on device and the sim has no camera. Gated by
                // `-CameraRapidFireProbe` and skipped under XCTest.
                CameraRapidFireProbeHarness()
            } else if CameraLoadProbe.enabled {
                // The device-truth LIVE LOAD probe (build-417 `cpu_resource` fix): builds the REAL CameraSession
                // (no SimRig) on the back camera AND the REAL live-detection FrameProcessor against the real
                // roster, then runs the live preview + detection pipeline for ~20s with NO captures, sampling the
                // process's cumulative CPU time and physical footprint and the detection cadence. It writes a
                // numbers-only JSON to Documents (wallSeconds, cpuSecondsUsed, avgCpuPercent, peakResidentMB,
                // previewFramesProcessed, detectionsRun, avgDetectionMs). DEVICE-ONLY — the GPU/CPU saturation
                // only reproduces on Carl's phone and the sim has no camera; this is the baseline-vs-after on the
                // continuous live cost. Gated by `-CameraLoadProbe` and skipped under XCTest.
                CameraLoadProbeHarness()
            } else if CaptureBurstProbe.enabled {
                // The device-truth BURST-MEMORY probe (rapid-fire capture crash — the MEMORY one): seeds a
                // FULL-RES (~12MP) face still and runs the REAL still pipeline (`CapturePipeline` +
                // `CaptureProcessor`) AND the REAL person-segmentation obscurer against the real roster, N=10
                // times in a rapid burst (~120ms apart), HOLDING each capture's full-res original until its
                // obscured render lands. It samples the process's physical footprint and tracks how many
                // originals stack up at once, then writes a numbers-only JSON to Documents (capturesRequested/
                // Completed, peakResidentMB, maxInFlight, avgObscureMs, sessionRunning). This is the
                // face-seeded reproduction the earlier faceless rapid-fire probe lacked + the before/after
                // instrument for the in-flight cap + reduced-resolution segmentation fix. Footprint numbers
                // are only TRUTH on device. Gated by `-CaptureBurstProbe` and skipped under XCTest.
                CaptureBurstProbeHarness()
            } else if PlatingRig.isActive {
                // The CARD-PLATING probe rig: mounts candidate `Section` plating treatments side by side in one
                // real `translucentCardList()`, so "does a Section read as one card or as N cards" — and whether
                // the system's inset-grouped container corner-clips a `.listRowBackground` — can be settled by
                // looking at it. Carries a swipe lane too, so swipe survival shows in the same shot. Gated by
                // `-PlatingRig`.
                PlatingRig()
            } else if OrganisationInviteRig.isActive {
                // The ORGANISATION-INVITATION sheet rig: mounts the REAL `OrganisationInviteView` as a real
                // sheet over a stub api, so the card's presentation detent can be judged by looking at it.
                // Built to settle whether the sheet's copy was too long or its measured detent never grew;
                // kept as the regression probe for the `.fixedSize` that fixed it. Pair with
                // `-OrgInviteReady` / `-OrgInviteWrongAccount` / `-OrgInviteAccepted` / `-OrgInviteUnavailable`.
                // Gated by `-OrganisationInviteRig`.
                OrganisationInviteRig()
            } else if StreamGlyphRig.isActive {
                // The animated Stream nav-glyph rig (#F11b): mounts the (file-private) `StreamMatrixGlyph` and a
                // full `.stream` `PeanutHandle` on a dark camera-like ground so the animated matrix-waterfall nav
                // glyph can be screenshotted + frame-grabbed on the camera-less sim without a signed-in account
                // (the real ring sits behind the sign-in gate). Gated by `-StreamGlyphRig`.
                StreamGlyphRig()
            } else if PhotographyRig.isActive {
                // The photographer-control rig (ADR-0025 §6): mounts the REAL
                // `ClickDetailPhotographySection` over eight seeded memberships — five MEMBER shapes
                // (on, awaiting, declined, never-asked, stale-granted-stamp) rendering the action row,
                // and three ADMIN shapes (on, off, awaiting) rendering the unchanged toggle — so both
                // branches can be screenshotted and judged side by side on the camera-less sim.
                // Gated by `-PhotographyRig`.
                PhotographyRig()
            } else if WhoIsThisRig.isActive {
                // The live-surface "Who is this?" teach-flow rig (item 52, PROTOCOL §4.7): mounts the REAL loupe
                // (`LightTableInspectEditor`) over a seeded blurred detected face with a two-member roster + a
                // deterministic teach collaborator, so the camera-less sim can real-tap the dialog, the un-blur,
                // and "Show anyway". Gated by `-WhoIsThisRig`.
                WhoIsThisRig()
            } else if TeleportSimRig.isActive {
                // The publish TELEPORT rig (build 901): mounts the REAL PublishBandRack + root TeleportRootOverlay
                // over a seeded strip-photo rect and auto-fires flickPublish, so the time-based teleport (drain,
                // channel, bottom-up reconstitution, one-glyph-per-lane handoff) can be screenshotted on the
                // camera-less sim. Gated by `-TeleportSimDemo`.
                TeleportSimRig()
            } else if CompassCardRig.isActive {
                // The compass pose-grid person-card rig (items 53/54): seeds a partial-pose person + a
                // two-look person through the real stores and lands on the first person's card, so the
                // camera-less sim can frame-grab and real-tap the compass. Gated by `-CompassCardRig`.
                CompassCardRig()
            } else if LightTableReproHarness.isActive {
                // The merged-toolbar + tool-card + loupe-manual-mask visual rig (AH feedback round): mounts the
                // REAL LightTableView from a seeded pocket on the camera-less sim, so the bar, the card's two-row
                // fit, and a placed manual mask's outline + handles can be screenshotted + real-tapped. Gated by
                // `-LightTableRepro`.
                LightTableReproHarness()
            } else if ClicksBrowseRig.isActive {
                // The Clicks-browse visual rig (Plan 2): mounts the REAL ClicksListView with a fake
                // ClicksReadApi returning a few sample Clicks, so the list / create / detail screens can
                // be screenshotted on the camera-less sim (production lacks list_my_clicks). Gated by
                // `-ClicksBrowseRig`.
                ClicksBrowseRig()
            } else if RosterExposureRig.isActive {
                // The Family-screen person-card EXPOSURE-PILL rig (Clicks UX pass item 4): seeds people
                // through the real RosterStore and mounts the REAL RosterListView with a fake exposure
                // read, so the per-person Click pills (in / pending / admin) + the "Only in My Family"
                // calm state render on the camera-less sim. Gated by `-RosterExposureRig`.
                RosterExposureRig()
            } else if JoinRig.isActive {
                // The Clicks-JOIN visual rig (Plan 3): mounts the REAL JoinView with a fake InvitesApi
                // returning a sample invite preview + a successful join, so the invite-preview and
                // joined-confirmation screens render camera-less (production lacks peek_invite/join_click,
                // which live on the Supabase staging branch). Gated by `-JoinRig`.
                JoinRig()
            } else if InviteSectionRig.isActive {
                // The invite-SECTION visual rig (Plan 3): mounts the REAL ClickDetailView for an admin
                // Click with an invite token pre-seeded, so the Share + Revoke state renders camera-less
                // (production lacks the durable-invite migration). Gated by `-InviteSectionRig`.
                InviteSectionRig()
            } else if PendingMembersRig.isActive {
                // The PENDING-MEMBERS admit rig (admit flow): mounts the REAL PendingMembersSection for
                // an admin Click with two pending accounts seeded, so the admit queue + per-row Admit
                // renders camera-less and the real distribute-then-admit orchestration runs against
                // succeeding fakes (production lacks migration 0017). Gated by `-PendingMembersRig`.
                PendingMembersRig()
            } else if OptInChildRig.isActive {
                // The CROSS-CLICK OPT-IN consent rig: mounts the REAL OptInChildView with fake crypto +
                // opt-in collaborators, so the child picker, consent copy, read-back gate, and Accept
                // render camera-less and the real recover → opt-in → wrap orchestration runs against
                // succeeding fakes (the live crypto round-trip needs staging-branch RPCs). Gated by
                // `-OptInChildRig`.
                OptInChildRig()
            } else if OptInApprovalsRig.isActive {
                // The ADMIN APPROVALS rig: mounts the REAL PendingApprovalsSection for an admin Click
                // with two named pending opt-ins seeded, so the approvals list + per-row Approve/Reject
                // renders camera-less and the real approve/reject runs against succeeding fakes. Gated
                // by `-OptInApprovalsRig`.
                OptInApprovalsRig()
            } else if WhoIsInRig.isActive {
                // The "WHO'S IN" rig (Clicks UX wave-2 #4/#6): mounts the REAL members subscreen +
                // the "Shared with you" recognised-people subscreen side by side for an admin viewer,
                // seeded by fakes, so the distinct "Members" (accounts, with rights tags + the admin
                // toggle) and recognised-people (opted-in persons) lists render camera-less (migrations
                // 0027/0028 live on the Supabase staging branch). Gated by `-WhoIsInRig`.
                WhoIsInRig()
            } else if DependentsListRig.isActive {
                // The DEPENDENTS-LIST rig: mounts the REAL ClickYourPeopleSubscreen for an admin viewer
                // who guards one of the two people recognised here, so the compact own-dependents list
                // (state pills + the whole-clear-set summary) and the per-dependent sub-page render
                // camera-less. Gated by `-DependentsListRig`.
                DependentsListRig()
            } else if ProcessInfo.processInfo.arguments.contains("-ShutterFeedbackRig") {
                // The synchronous-shutter-feedback rig (item 55): the real viewfinder + shutter button over a
                // camera-less SimRig backend, with the event log on, so a rig can real-tap and assert timing.
                ShutterFeedbackRig()
            } else if ClicksPillRig.isActive {
                // The Clicks-pill visual rig (Clicks UX wave 2): the real viewfinder with a seeded
                // contributing-Clicks set, so the merged Clicks pill + dropdown are screenshot-able on the
                // camera-less sim. Pair with `-ClicksPillOpen` / `-ClicksPillEmpty`. Gated by `-ClicksPillRig`.
                ClicksPillRig()
            } else if PremisesRig.isActive {
                // The PREMISES "Places" rig (premises management UI, Slice 5): mounts the REAL
                // PlacesSubpageView (+ the map editor it opens) for an admin school Click, seeded by
                // a mutable fake PremisesApi + a fixed location, so the places subpage, mint-with-default →
                // editor, address search, the permanent/time-limited badge, and the unrestricted-scope delete
                // render camera-less (migration 0021's premises RPCs live on the Supabase staging branch;
                // production lacks them, and the sim has no GPS). Pair with `-PremisesRigEmpty` for the
                // "recognises everywhere" banner. Gated by `-PremisesRig`.
                PremisesRig()
            } else if StreamingUIRig.isActive {
                // The PRODUCTION myClick Streaming surfaces (post-v1.0, gated): the Publish (Light
                // Table) + Stream (receive) UI built against the swappable `StreamRelayApiClient` seam,
                // driven by an in-memory `MockStreamRelayApiClient` (no relay, no crypto, no Supabase).
                // Additive + isolated — it changes nothing about the real Light Table / camera / capture
                // pipeline. Gated by `-StreamingUI` (chooser), `-StreamingUIPublish`, `-StreamingUIStream`
                // (deep-launch for screenshots), `-StreamingUILapsed` (the count-only entitlement gate).
                StreamingUIRig()
            } else if ProcessInfo.processInfo.arguments.contains("-RingNav") {
                // The THREE-surface RING navigation prototype (dev-gated): Stream — Camera — Light Table arranged
                // as a wrapping ring, extending the proven CameraStreamShell peer pattern, with the new PeanutHandle
                // edge handles. Mounts the REAL ViewfinderView (camera), the REAL live Stream composition, and a
                // seeded REAL Light Table session. Additive + isolated — the default camera path (mainScene below)
                // is byte-unchanged. Gated by `-RingNav`; also reachable in-app via Settings > Developer > "Ring nav
                // (prototype)". See RingNavShell.swift.
                // STRUCTURALLY IDENTICAL to `mainScene` — just `RingNavShell` instead of `ViewfinderView`, with NO
                // extra wrapping reader. RingNavShell makes the camera (ViewfinderView) its OUTERMOST view, so the
                // camera sizes itself and full-bleeds exactly like the direct mount; the overlays measure their own
                // width for the off-screen offset, so no injected glass width is needed.
                NavigationStack {
                    RingNavShell(model: viewfinder, queue: viewfinder.reviewQueue, settings: settings,
                             streamHolder: streamHolder,
                             pendingStreamRoute: $pendingStreamRoute)
                        .toolbar(.hidden, for: .navigationBar)
                }
                .environmentObject(settings)
                .environmentObject(session)
                // Offline Mode (K14): inject connectivity into the dev RingNav scene too so its viewfinder
                // resolves the same `@EnvironmentObject ConnectivityModel` the default scene does.
                .environmentObject(connectivity)
                // Phase 1: the single roster publisher, injected so the Clicks opt-in picker (and any
                // surface that wants the live, reinstall-healed list) reads it. Recognition is unaffected —
                // it reads `authority.store` directly via the viewfinder.
                .environmentObject(roster)
                .liveFrameStore(viewfinder.liveFrameStore)
                .cardSurfaceOpacity(settings.cardOpacity)
                .injectDevAccountSwitcher(devAccountSwitcher)
            } else {
                mainScene
            }
            #else
            mainScene
            #endif
    }

    @ViewBuilder
    private var mainScene: some View {
            NavigationStack {
                // THE THREE-SURFACE RING IS NOW THE DEFAULT (Carl, build 951+). RingNavShell makes the camera
                // (ViewfinderView) its OUTERMOST view and rides the Stream / Light Table as plain `.overlay`
                // surfaces that slide over it — so the camera still sizes itself and full-bleeds exactly like the
                // direct mount (the hard-won build-946 recipe; see RingNavShell.swift). Landscape works because
                // the viewfinder's own geometry is never constrained AND the live-preview orientation map is now
                // landscape-ADAPTIVE: in landscape the preview is handed a true landscape orientation so it fills
                // the screen upright (it used to be pillarboxed — the orientation map resolved both landscapes to
                // the portrait value; fixed in CameraSession.orientation(for:position:)). This replaces the bare
                // `ViewfinderView` mount that the peer-nav revert had restored; the ring graduated from the
                // `-RingNav` dev gate to the default once it was proven on glass. docs/myclick-streaming.md §15.
                RingNavShell(model: viewfinder, queue: viewfinder.reviewQueue, settings: settings,
                             streamHolder: streamHolder,
                             pendingStreamRoute: $pendingStreamRoute)
                    // No coral anywhere (issue #135). The viewfinder's People / Clicks / Settings glyphs are
                    // tinted plain white to match the rest of the viewfinder chrome — but that tint is scoped
                    // INSIDE ViewfinderView (on the floating nav-chip cluster, see `navChips`), NOT applied here
                    // on the NavigationStack root. A root `.tint(.white)` leaked down the environment into every
                    // pushed / sheet-presented card screen (My Family, Settings, Clicks, premises), where a plain
                    // List `Button`'s label is drawn in the tint colour — white-on-white, so the affordances
                    // rendered as EMPTY white cards (the "Enroll a Person" label was invisible). The chrome still
                    // reads white because each glyph sets its own colour AND `navChips` re-applies `.tint(.white)`
                    // locally; nothing now poisons the destinations. White, not a new accent — the signature
                    // colour is still pending the brand sprint and must never be coral.
                    //
                    // Layer 1 (floating tool pill): the People / Clicks / Settings chrome no longer lives on a
                    // system nav bar. That full-width bar sat above the draggable FloatingToolPill and ATE the
                    // pill's touches when the pill was dragged into the top band — trapping it there across
                    // launches (the position persists). The chrome now renders as fixed floating chips INSIDE
                    // ViewfinderView (an overlay below the pill), so we hide the root nav bar ALWAYS. This also
                    // shrinks the root content's top safe-area inset to just the Dynamic Island. Pushed screens
                    // (People / Settings) are separate pushed views and keep their own nav bars + back buttons.
                    .toolbar(.hidden, for: .navigationBar)
            }
            // Version history "What's New" announcement (PR1). On the first launch after a marketing-version
            // change, raise the major modal or the minor toast over the camera root, once. A no-op when there
            // is nothing unseen to announce. Mounted here at the camera root so it presents above the whole
            // stack. Only a marketing-version bump triggers it — never a build-number-only rebuild.
            .whatsNewAnnouncement(settings: settings)
            // Inject app settings into the whole navigation stack so destinations pushed from the toolbar
            // (People -> Enroll) can read the gated developer readout flag via @EnvironmentObject.
            .environmentObject(settings)
            // Inject the auth session so Settings -> Account (SignInView) binds to the same model the
            // onOpenURL magic-link handler refreshes — the view flips signed-in after the callback.
            .environmentObject(session)
            // Offline Mode (K14): inject the connectivity model so the top My Clicks button shows the
            // offline indicator + tap-to-reconnect, and so the offline banner can present over the camera.
            .environmentObject(connectivity)
            // Phase 1: inject the single roster publisher over the whole nav stack so the Clicks browse +
            // detail screens read the live, reinstall-healed list (the bug fix: the opt-in picker no longer
            // shows an empty roster right after a reinstall). Recognition still reads `authority.store`
            // directly through the viewfinder, so it stays byte-identical.
            .environmentObject(roster)
            // Inject the shared live-frame store so every card screen's `translucentCardList()` frosts the
            // REAL camera feed (the same `FrostedViewfinderBackdrop` the Light Table uses). It mirrors the
            // viewfinder's obscured display frame; screens that hold the model can still pass it explicitly.
            .liveFrameStore(viewfinder.liveFrameStore)
            // Drive the dark-glass card opacity from the user's "Card transparency" setting. Because this
            // root observes `settings` (@StateObject), dragging the slider re-pushes the value and every
            // `translucentCardList()` below re-renders live.
            .cardSurfaceOpacity(settings.cardOpacity)
            // DEBUG only: inject the multi-account switcher so Settings -> Developer -> Accounts (dev)
            // binds to the same store the onOpenURL add-account branch drives. Compiled out of the
            // public build along with the rest of the switcher, so the App Store binary is unaffected.
            .injectDevAccountSwitcher(devAccountSwitcher)
    }

    /// The root sign-in gate overlay (#14). A thin wrapper that renders `SignInGateView` for the
    /// current `AuthSessionModel.gate`.
    ///
    /// It used to also observe the shared `LiveFrameStore` and inject it downward, because the gate's
    /// backdrop was a frosted live viewfinder that had to repaint as frames arrived. The gate's ground
    /// is now a flat near-black, and the camera is stopped outright while the gate is up, so there is
    /// no frame to observe and nothing downstream that wants one — the observation is gone rather than
    /// left in place driving redraws for a picture nobody draws.
    /// A50 — what the app-switcher card shows instead of the last screen.
    ///
    /// Opaque, full-bleed, and branded rather than blank: a black rectangle in the switcher reads as a crashed
    /// or broken app, and the card is the one place myClick is seen alongside every other app on the phone. The
    /// mark and wordmark are the sign-in gate's, so the two branded surfaces in the product cannot drift apart.
    ///
    /// Clamped to the camera-measured glass width for the same reason the gate is: this `.overlay` inherits an
    /// inflated width from the composited root (~655pt against 402pt of real glass), so content centred in the
    /// inherited space lands off-centre on the device. The COVER itself is deliberately unclamped — it must be
    /// at least the size of the screen and being larger is harmless; only the mark needs to know where centre is.
    private struct PrivacyCoverOverlay: View {
        var screenWidth: CGFloat

        var body: some View {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 18) {
                    Image("BrandIcon")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 96, height: 96)
                        .accessibilityHidden(true)
                    // A61 — the shared mark, so the cover and the sign-in gate cannot drift apart.
                    MyClickWordmark()
                }
                .frame(width: screenWidth > 0 ? screenWidth : nil)
            }
            // The cover is not a surface anyone interacts with — it exists for a camera, not a finger — but it
            // must swallow taps rather than let them reach the app underneath while it is up.
            .contentShape(Rectangle())
            .onTapGesture {}
            .accessibilityLabel("myClick")
            .accessibilityIdentifier("app.privacyCover")
        }
    }

    private struct SignInGateOverlay: View {
        @ObservedObject var session: AuthSessionModel
        /// The camera-measured true glass width (`viewfinder.deviceScreenSize.width`), threaded down so
        /// the gate content can clamp itself to the real glass (see the `.overlay` comment above).
        var screenWidth: CGFloat
        /// The held invite, so an invited newcomer meets the gate's invite variant.
        var invite: PendingInviteStore.PendingInvite?
        /// A39 — an Organisation invitation the user is part-way through, so somebody who has just
        /// signed out on purpose to come back on the invited address is told it is still waiting.
        var organisationInvite: PendingOrganisationInviteStore.Pending?

        var body: some View {
            SignInGateView(session: session, screenWidth: screenWidth,
                           invite: invite, organisationInvite: organisationInvite)
                .environmentObject(session)
        }
    }

    /// The shared switcher in a developer build, `nil` otherwise. Read by the gated
    /// `injectDevAccountSwitcher` modifier below; the whole surface vanishes from the public build.
    private var devAccountSwitcher: DevAccountSwitcherRef? {
        #if MYCLICK_ACCOUNT_SWITCHER
        DevAccountSwitcherRef(accountSwitcher)
        #else
        nil
        #endif
    }

    /// Recompute and write the app-icon badge (#362a / notification accumulation #1). The total is the social
    /// action count (admits + approvals across admin Clicks, from a fresh `badgeCounts.load()`) PLUS the Light
    /// Table's unresolved-capture count PLUS inbound Stream unseen. Local only — NO push (push is v2); this
    /// just sets the app's own icon badge so a backgrounded app still surfaces what is waiting.
    ///
    /// We request LOCAL badge authorization (badge only — no alert, no sound) before the first write; if the
    /// user declines, `setBadgeCount` simply has no visible effect, so this stays fail-soft (no crash, no
    /// fallback). A thrown error from the badge set is logged and swallowed — the badge is a convenience cue,
    /// never load-bearing.
    @MainActor
    private func refreshAppIconBadge() async {
        // Refresh the social counts first so the badge reflects the latest action total (fail-soft: a failed
        // load keeps last-known, per the model's §9 contract).
        await badgeCounts.load()
        let total = badgeCounts.totalActionable(
            lightTableCount: viewfinder.onTableCount,
            streamUnseenCount: streamHolder.model.inboundUnseenCount
        )

        let center = UNUserNotificationCenter.current()
        // Badge-only authorization. Requested every time is fine — once granted the OS returns immediately
        // without re-prompting; if the user declined, the set below is a silent no-op.
        _ = try? await center.requestAuthorization(options: [.badge])
        do {
            try await center.setBadgeCount(total)
        } catch {
            // The badge is a convenience cue, not load-bearing — log and carry on, never crash.
            AuthDiagnostics.log.error("app-icon badge set failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
