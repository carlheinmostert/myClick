import SwiftUI
import UIKit
import RecognitionKit

/// THE MY CLICKS HUB (item 19) — the single scrollable home for everything Clicks, presented as a sheet
/// from the viewfinder's "My Clicks" button. It REPLACES the old contributing-Clicks dropdown, the
/// standalone "Manage all your Clicks" screen (`ClicksListView`), and the separate "My Family" viewfinder
/// button — folding all three into one list.
///
/// ## What it shows (hub redesign)
///
/// A pinned title bar ("My Clicks" + "+ Add a Click"), then every Click grouped by AVAILABILITY:
///   * **Pinned — My Family** (no section header) — always top, always recognising; no eye toggle, no share
///     rail; tap opens the family roster (`RosterListView`).
///   * **Everywhere** — unrestricted-scope Clicks that are unmuted and geo-eligible; always shown (empty
///     state when none).
///   * **\<Place label\>** (0..N) — location-gated Clicks currently at that place, unmuted; header is the
///     triggering premises label only.
///   * **Unavailable** — out-of-premises Clicks and any non-family Click muted this session; caption says
///     why ("Not at \<place\>" or "Turned off for this session"). Family never appears here.
///   * **Waiting to join** — dimmed pending rows, unchanged.
///
/// Each active row: a left action rail (share top / eye bottom, non-family only), name + owed badge + chevron,
/// and an N/M + scope-icon caption (globe = everywhere, mappin = place-gated — no place name on the row).
/// Share is always tappable for every member (admin still gates admission, not sharing). Matrix rain on streaming rows.
struct MyClicksHubView: View {
    /// The viewfinder model — the live recognition union (`contributingClicks`) + the session mute set
    /// (`mutedClickIDs` / `toggleMute`) + the shared `RosterStore` the family row enrols into.
    @ObservedObject var model: ViewfinderModel
    /// The signed-in session — `ClickDetailView` and the invite-share path bind it.
    @ObservedObject var session: AuthSessionModel

    /// The Clicks list + on-device name resolution (reused from the retired manage screen).
    @StateObject private var clicks = ClicksListModel()
    /// The server-blind owed-approval counts behind the per-row + summed badges. OWNED BY THE VIEWFINDER
    /// and passed in, so the "My Clicks" BUTTON badge (the summed total) and the hub's per-row badges read
    /// ONE source — they can never disagree, and a decrement after acting updates both at once.
    @ObservedObject private var counts: ActionableCountsModel
    /// Stale-state for the persisted hub bundle (offline tolerance / last sync age).
    @ObservedObject private var hubSync: ClicksHubSyncCoordinator

    /// The enrolment-side match threshold the family row's `RosterListView` uses, threaded from the
    /// viewfinder so enrolment matching tracks the camera (dev override in developer builds, the
    /// calibrated constant otherwise). Passed in rather than recomputed so the hub holds no policy.
    let rosterMatchThreshold: Double
    /// The DEBUG account-switch stamp the family `RosterListView` + a reload observe (constant 0 in
    /// production). Threaded so a switched-in account sees its own list promptly.
    let accountGeneration: Int

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    /// Drives the "+ Add a Click" sheet/push target.
    @State private var showCreate = false
    /// Louder, transient signal for a FAILED manual refresh only (the toolbar refresh-icon tap) — a
    /// dismissible banner over the hub, on top of the quiet always-on footer line (belt and suspenders).
    /// Deliberately NOT driven by `hubSync.lastSyncError` directly: a passive/background sync failure
    /// (foreground re-sync, revision-check) must stay quiet — this only fires from `manualRefresh()`,
    /// the explicit user-initiated refresh path, so the loud path never nags on background activity.
    @State private var showRefreshFailedBanner = false
    /// The in-flight auto-dismiss timer for the banner above, cancelled/replaced on each new failure so a
    /// rapid double-tap of the refresh button doesn't race two dismiss timers against each other.
    @State private var bannerDismissTask: Task<Void, Never>?
    /// The programmatic navigation target a row tap opens. Programmatic (not a `NavigationLink` row) on
    /// purpose: each row also carries its own tappable controls (the eye toggle, the share button), and a
    /// `NavigationLink` row in a `List` swallows those nested taps — so the row's NAME area drives this
    /// state while the controls stay independent buttons with correct hit-testing.
    private enum HubRoute: Hashable {
        /// Open a Click's detail screen (keyed by Click id; the row is resolved from the loaded list).
        case click(UUID)
        /// Open the family / My Family roster (enrol) page.
        case family
    }
    /// The navigation PATH (not a single-item `.navigationDestination(item:)`) so a deep push can be
    /// replaced wholesale. The "Enrol someone new" link fires from DEEP in the stack (hub → ClickDetail →
    /// Recognised people → the link); a single-item route can't pop-and-renavigate from there, so it
    /// silently no-ops. A path lets the link set `path = [.family]` — clearing the deep stack AND pushing
    /// My Family in one assignment — which reliably lands the user in the enrol flow.
    @State private var path: [HubRoute] = []

    /// A Click rename that failed on its way out, escalated from `ClickDetailView` once that screen was
    /// gone (see `RenameFailureSink`). Shown here because this hub is the one surface still on screen
    /// by then — and because the list behind the alert is showing the OLD name, which is exactly the
    /// context that makes the message make sense.
    @State private var renameFailure: String?

    /// True when the `.family` route was opened by a Click's "Enrol someone new" link (vs the family row
    /// tap) — it ARMS enrolment on the pushed `RosterListView` so the user lands ready to enrol. Reset
    /// whenever the route changes so a later plain family-row tap never inherits the armed state.
    @State private var familyAutoEnrol = false

    @MainActor
    init(model: ViewfinderModel,
         session: AuthSessionModel,
         counts: ActionableCountsModel,
         rosterMatchThreshold: Double,
         accountGeneration: Int = 0,
         hubSync: ClicksHubSyncCoordinator = .shared) {
        self.model = model
        self.session = session
        self.counts = counts
        self.hubSync = hubSync
        self.rosterMatchThreshold = rosterMatchThreshold
        self.accountGeneration = accountGeneration
    }

    // MARK: - Derived groupings

    /// Per-Click PLACEMENT (item #3), keyed by Click id — the live geo-eligibility signal the camera computed
    /// for every active non-family Click. Drives Everywhere vs place-section vs Unavailable grouping.
    ///
    /// PERF (MED-1): computed ONCE per body pass into a local in `body` and threaded down to the row list,
    /// NOT a computed property re-evaluated per row inside `isHere()` (which was O(N²) in the number of
    /// Clicks — every row rebuilt the whole dictionary). Kept here as a static helper so both the local and
    /// any future caller share one definition.
    private static func placementMap(_ placements: [BackendRosterProvider.ClickPlacement])
        -> [UUID: BackendRosterProvider.ClickPlacement] {
        Dictionary(placements.map { ($0.clickID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The account's enrolled people count — the family row's "people count" (item 19).
    private var enrolledPeopleCount: Int { model.store.all().count }

    /// The footer's ALWAYS-shown "last updated" line — renders regardless of staleness, so a successful
    /// manual refresh visibly advances to "just now" instead of the footer disappearing (the old
    /// `hubIsStale`-gated behaviour made a successful sync look like nothing happened).
    static func lastUpdatedCopy(lastSynced: Date, relativeTo now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        let relative = formatter.localizedString(for: lastSynced, relativeTo: now)
        return "Clicks list last updated \(relative)."
    }

    /// The secondary staleness caption, shown ADDITIONALLY under the always-on "last updated" line when
    /// the snapshot has passed its freshness window — staleness is now a secondary cue, not a gate on
    /// whether the footer renders at all.
    static let staleSecondaryCopy =
        "Recognition uses your last-known people until we sync again — revocations apply on the next sync."

    /// Shown after a manual refresh attempt fails — a visible "it didn't work" signal (fail-loud), since
    /// the coordinator used to only log the failure while the UI silently kept spinning-then-stopping.
    static let refreshFailedCopy = "Refresh failed. Showing your last-known Clicks list."

    /// AN10 — the generic section header/caption a live-but-unnamed recognising Click wears in place of a
    /// pin. No place name (the whole point is that the premises has none yet), just the honest, positive
    /// state. A section header like "Everywhere" / "Checking", not a policy reason string.
    static let recognisingHereUnnamedCaption = "Recognising here"

    /// AN10 — the gentle name-the-place nudge shown beneath a `.recognisingHereUnnamed` row. A lightweight,
    /// additive affordance that routes to the Click where its place can be named inline.
    static let nameThePlaceNudge = "Name this place"

    static let connectToLoadCopy =
        "Connect to load your Clicks. We need one online refresh before this list can appear offline."

    /// The My Family row's spoken label — folds the enrolled count AND any owed co-guardian requests into
    /// one phrase, so VoiceOver reads the same facts the row's caption + attention badge show (mirrors the
    /// My Clicks button's label). Static and pure so it is testable without mounting the hub.
    static func familyRowAccessibilityLabel(enrolledPeopleCount: Int,
                                            coGuardianRequests: Int,
                                            isStale: Bool) -> String {
        var phrase = "My Family. \(enrolledPeopleCount) enrolled."
        if coGuardianRequests > 0 {
            // Plain interpolation, NOT `^[…](inflect: true)`: that markup is only resolved by
            // `LocalizedStringKey`, and this is a plain `String` handed to `.accessibilityLabel` — the
            // markup would be spoken verbatim.
            let noun = coGuardianRequests == 1 ? "co-guardian request" : "co-guardian requests"
            phrase += isStale
                ? " \(coGuardianRequests) \(noun) waiting on you, last known."
                : " \(coGuardianRequests) \(noun) waiting on you."
        }
        phrase += " Opens your family to enrol."
        return phrase
    }

    /// Hub streaming rows keep `.animated` motion and pause via `HubScrollDecorationPolicy.matrixAnimates`
    /// while the list is scrolling (X12 — permanent `.frozen(at: 0)` was the build-1598 resume regression).
    static let rowMatrixMotion: MatrixFlowMotion = .animated

    var body: some View {
        // PERF (HIGH-1 + MED-1): take VALUE snapshots of the live recognition state ONCE here, then hand
        // them to an `.equatable()` child row list. `ViewfinderModel` forwards the Light Table's
        // `objectWillChange`, so the hub — which holds `@ObservedObject model` for the live mute/placement
        // data it genuinely needs — is invalidated far more often than its rows actually change. The child
        // compares these snapshots by value (`HubRowList: Equatable`); a tick that moved none of them leaves
        // them all equal, so the expensive List body (the rows, the per-Click groupings, the placement
        // dictionary) is SKIPPED and only recomputes on a real data change (a mute, a placement refresh, a
        // Clicks/counts reload). The per-camera-frame traffic no longer reaches this body at all: the
        // display frame lives on `model.livePreview` (AF99c), which nothing here observes, and the frosted
        // backdrop tracks the camera through the injected `LiveFrameStore` (see `.translucentCardList()`
        // below) — so the live feed stays smooth while the hub never re-renders at framerate.
        let placements = Self.placementMap(model.clickPlacements)
        let recognising = Set(model.contributingClicks.map(\.clickID))
        // F6-H1 (device fix, build 1116): the pop-to-root closure is extracted ONCE here so it can be
        // installed not only on the stack's root content (the original wiring) but ALSO directly on each
        // `.navigationDestination` destination below. SwiftUI does NOT reliably propagate custom
        // `@Environment` values (like `\.popToFlowRoot`) through `.navigationDestination` destinations
        // on iOS 17+ — confirmed on device by the `doneToFlowRoot.render.isAvailable:false` log lines
        // firing from the pushed `ClickDetailView` despite the action being installed on `HubRowList`.
        // `@EnvironmentObject` (e.g. `session`, `roster`) DOES propagate, but a custom `EnvironmentKey`
        // does not. The reliable fix is to install the action on each destination view directly: the env
        // set on a view IS read by that view's own modifiers, so `.doneToFlowRoot()` on the wrapped
        // destination reads the real closure. The root-content install below is kept too (harmless, and
        // the inert default still governs anywhere a destination wasn't wrapped).
        let popToRoot: () -> Void = {
            // #region agent log
            // F6-H1 + F6-H4: log the popToFlowRoot closure firing + the nav state BEFORE it mutates.
            // H1: is this closure the one the Done button actually reaches on device? H4: does it clear
            // BOTH path AND showCreate (the 7f6eac9c fix), or only one?
            F6LT3DebugLog.event("hub.popToFlowRootFired", hypothesisId: "F6-H1/F6-H4",
                                payload: ["pathBefore": path.count,
                                          "showCreateBefore": showCreate])
            // #endregion
            path.removeAll()
            showCreate = false
            // #region agent log
            F6LT3DebugLog.event("hub.popToFlowRootDone", hypothesisId: "F6-H1/F6-H4",
                                payload: ["pathAfter": path.count,
                                          "showCreateAfter": showCreate])
            // #endregion
        }
        // Extracted destination callbacks (F6-H1 + LT-3 double-fire). Hoisting these OUT of the
        // `.navigationDestination` switch keeps each case's expression simple enough for the Swift
        // type-checker (an inline `Task { await … ; await … }` inside a switch case + a trailing
        // `.popToFlowRootAction` blew the "unable to type-check in reasonable time" budget).
        let rosterOnChange: () -> Void = { Task { await model.refreshRoster(); await reload() } }
        let clickDetailOnChange: () -> Void = { Task { await model.refreshRoster(); await reload() } }
        let createDetailOnChange: () -> Void = { Task { await model.refreshRoster(); await reload() } }
        // The create-flow's onCreated (LT3-H1 instrumentation + refresh). Hoisted as a local so the
        // `CreateClickView(...)` call site stays a simple labeled-argument list (the inline closure with
        // nested F6LT3DebugLog calls + a Task blew the type-checker's budget).
        let createOnCreated: () -> Void = {
            // #region agent log
            // LT3-H1: log the onCreated closure ENTRY — the prime suspect is that this closure never
            // fires on device (the create RPC succeeds but the closure isn't wired to the real button
            // action). If this line is absent in the log while the create RPC success line IS present,
            // H1 is confirmed.
            F6LT3DebugLog.event("hub.createOnCreatedFired", hypothesisId: "LT3-H1",
                                clickID: F6LT3DebugLog.lastCreatedClickID)
            // #endregion
            Task {
                await model.refreshRoster()
                await reload()
                // #region agent log
                // LT3-H1 + LT3-H2: log that the refreshRoster + reload chain completed, so we can
                // correlate it with the roster-fetch count line from refreshRoster.
                F6LT3DebugLog.event("hub.onCreatedChainDone", hypothesisId: "LT3-H1/LT3-H2",
                                    clickID: F6LT3DebugLog.lastCreatedClickID)
                // #endregion
            }
        }
        NavigationStack(path: $path) {
            HubRowList(
                clicks: clicks,
                counts: counts,
                session: session,
                placements: placements,
                recognisingIDs: recognising,
                mutedClickIDs: model.mutedClickIDs,
                enrolledPeopleCount: enrolledPeopleCount,
                onToggleMute: { clickID in model.toggleMute(clickID: clickID) },
                onOpenClick: { clickID in path.append(.click(clickID)) },
                onOpenFamily: {
                    // A plain family-row tap opens the roster to browse/enrol manually — it must NOT inherit
                    // the armed-enrolment state the "Enrol someone new" link sets, so clear it first.
                    familyAutoEnrol = false
                    path.append(.family)
                },
                hubIsStale: hubSync.isStale,
                hubLastSyncedAt: hubSync.lastSyncedAt,
                hubNeedsConnect: hubSync.needsConnectToLoad,
                hubRefreshFailed: hubSync.lastSyncError != nil,
                // COVERED: a pushed destination (`path`) or the create flow
                // (`showCreate`, an isPresented destination that never enters `path`)
                // hides the whole list. Both routes must be here or the rain keeps
                // running behind the screen that covered it.
                isCovered: !path.isEmpty || showCreate)
            .equatable()
            // DONE-TO-ROOT (#4) + in-app enrol route (F6): install BOTH environment actions on the stack's
            // ROOT CONTENT, INSIDE the NavigationStack — NOT on the stack itself. A `.navigationDestination`
            // destination inherits the environment from the stack's ROOT content, not from modifiers wrapping
            // the NavigationStack from the outside; installed outside, every pushed screen (a Click, its
            // Members/Recognised-people/Places subscreens, a place editor, My Family, enrolment) read the
            // inert default, so their "Done" never appeared and the "Enrol someone new" link no-oped. Placed
            // here, the whole pushed stack sees the real closures: "Done" clears the path back to the hub in
            // one tap (distinct from the system back chevron's one hop), and the enrol link arms enrolment and
            // replaces the path with `[.family]`.
            // DONE-TO-ROOT (F6): the closure clears BOTH the path-based destinations AND the
            // isPresented-based create sheet. CreateClickView is pushed via `showCreate`
            // (`.navigationDestination(isPresented:)`), NOT via `path`, so `path.removeAll()`
            // alone is a no-op when the user is inside the create flow (path is empty there) and
            // "Done" in the pushed ClickDetailView would leave the stack nested. Clearing
            // `showCreate` dismisses CreateClickView AND the ClickDetailView it pushed, landing
            // back at the hub root in one tap. The `enrolNewDependentAction` clears it for the
            // same reason — a "Enrol someone new" tap fired from a just-created Click's detail
            // must pop the create sheet before pushing the family route.
            .popToFlowRootAction(popToRoot)
            // THE SURVIVING-ANCESTOR RENAME SINK. Installed here for the same reason
            // `.popToFlowRootAction` is: a `.navigationDestination` inherits the environment from the
            // stack's ROOT content, not from modifiers wrapping the stack. A Click rename that fails
            // while its detail screen is being torn down (Done, the back chevron, backgrounding) has
            // no alert of its own left to present on — this hub outlives the whole drill-through, so
            // the message lands here instead of being silently dropped.
            .renameFailureSink { renameFailure = $0 }
            .enrolNewDependentAction {
                familyAutoEnrol = true
                showCreate = false
                path = [.family]
            }
            // The frosted backdrop reads the injected `LiveFrameStore` (NOT `model.livePreview.displayImage`) so the hub
            // body no longer touches the per-frame published frame — that's what lets the `.equatable()` child
            // above skip its body on a frame tick. The store is re-injected onto this sheet by ViewfinderView,
            // and resolves to the SAME obscured display frame the Light Table floats over.
            .translucentCardList()
            // The escalated rename failure (see `.renameFailureSink` above). Same title and copy as the
            // alert on `ClickDetailView`, deliberately: it is the same failure, and only the screen it
            // can be shown on has changed.
            .alert("Couldn't save that name",
                   isPresented: Binding(get: { renameFailure != nil },
                                        set: { if !$0 { renameFailure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(renameFailure ?? "")
            }
            .navigationTitle("My Clicks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        Task { await manualRefresh() }
                    } label: {
                        HubRefreshIcon(isSyncing: hubSync.isSyncing)
                    }
                    .accessibilityIdentifier("hub-refresh")
                    .accessibilityLabel("Refresh Clicks list")
                    // The "+ Add a Click" labelled button, pinned beside Refresh on the title bar's left.
                    Button {
                        showCreate = true
                    } label: {
                        Label("Add a Click", systemImage: "plus")
                    }
                    .accessibilityIdentifier("hub-add-click")
                    .accessibilityLabel("Add a Click")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $showCreate) {
                // LT-3 part 1 + F6-H1 + LT-3 double-fire: built in `createDestination(...)` (a @ViewBuilder
                // helper) — same type-check-budget reason as `hubDestination`. See the helper for what each
                // threaded closure is for.
                createDestination(onCreated: createOnCreated,
                                  popToFlowRoot: popToRoot,
                                  onChange: createDetailOnChange)
            }
            // Programmatic row navigation (so per-row controls keep their taps, see `HubRoute`). Path-based
            // so the "Enrol someone new" link can replace a deep stack with `path = [.family]` (see `path`).
            // F6-H1: the wrapped destinations are built in `hubDestination(for:...)` (a @ViewBuilder helper
            // with an explicit `some View` return) so the per-case `.popToFlowRootAction(popToRoot)` wraps
            // don't blow the type-checker's "unable to type-check in reasonable time" budget — the switch
            // body here is a single method call, and the helper isolates each case's view construction.
            .navigationDestination(for: HubRoute.self) { route in
                hubDestination(for: route,
                               popToRoot: popToRoot,
                               rosterOnChange: rosterOnChange,
                               clickDetailOnChange: clickDetailOnChange)
            }
        }
        // Louder manual-refresh-failed signal (belt and suspenders with the quiet footer line below).
        // Reuses the OfflineModeBanner visual idiom (same card/monochrome+blue styling) rather than a new
        // banner style, but is its own transient, auto-dismissing instance — the offline banner is a
        // sticky "mode engaged" state, this is a one-shot "that refresh didn't work" toast.
        .overlay(alignment: .top) {
            if showRefreshFailedBanner {
                RefreshFailedBanner(onDismiss: { dismissRefreshFailedBanner() })
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showRefreshFailedBanner)
        // NOTE (F6): the `.popToFlowRootAction` + `.enrolNewDependentAction` that used to sit HERE (wrapping
        // the NavigationStack) are now installed on the stack's ROOT CONTENT above (`HubRowList`), because a
        // `.navigationDestination` destination does NOT inherit an environment set on the stack from the
        // outside — only from the root content inside it. That's what makes the pushed screens' "Done" and
        // the "Enrol someone new" link work.
        // Reset the armed flag whenever the path no longer ends at the family enrol push, so a later plain
        // family-row tap (which pushes `.family` with the flag already cleared to false) never inherits it.
        .onChange(of: path) { _, newPath in
            if newPath.last != .family { familyAutoEnrol = false }
        }
        .task { await reload() }
        // X12: also prewarm from whatever the list already hydrated (ClickNameCache) before reload returns.
        .onAppear { prewarmHubMatrixRain() }
        // Freshness (§8): reload list + counts when the hub returns to the foreground (e.g. after the
        // join sheet dismisses and a new pending row + stashed link name should appear).
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await reload() } }
        }
        .onChange(of: accountGeneration) { _, _ in Task { await reload() } }
    }

    /// Stale-while-revalidate: the list hydrates from `ClickNameCache` on init; this refresh updates in the
    /// background without blocking the first paint. Owed counts refresh in parallel.
    private func reload() async {
        async let list: Void = clicks.load()
        async let owed: Void = counts.load()
        _ = await (list, owed)
        // X12: raster Reduce-Motion / permanently-frozen rain bitmaps before the user scrolls so the
        // first flick never pays UIGraphicsImageRenderer on the main thread.
        prewarmHubMatrixRain()
    }

    /// Seeds the process-wide Matrix bitmap cache for every streaming Click currently in the hub list
    /// (Reduce Motion + any `.frozen` caller). Animated hub rows use paused TimelineView instead.
    private func prewarmHubMatrixRain() {
        let seeds = clicks.clicks
            .filter(\.streamingEnabled)
            .map { MatrixFlowView.clickSeed(for: $0.clickID) }
        MatrixFlowRasterCache.prewarmHubRain(seeds: seeds)
    }

    /// Manual hub refresh: full encrypted snapshot bundle, then rebind list + owed badges from cache/API.
    /// This is the ONLY caller that arms the loud banner/haptic — an explicit, user-initiated refresh that
    /// fails gets the attention-grabbing treatment; passive/background sync (foreground re-entry, the
    /// revision-check short-circuit) stays on the quiet footer line only, so the loud signal never nags.
    private func manualRefresh() async {
        await hubSync.sync()
        await reload()
        if hubSync.lastSyncError != nil {
            Haptics.refreshFailed()
            bannerDismissTask?.cancel()
            withAnimation { showRefreshFailedBanner = true }
            bannerDismissTask = Task {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                await MainActor.run { withAnimation { showRefreshFailedBanner = false } }
            }
        }
    }

    /// Manual dismiss (the banner's own X) — cancels the pending auto-dismiss so it doesn't fire a
    /// redundant no-op animation after the user already tucked it away.
    private func dismissRefreshFailedBanner() {
        bannerDismissTask?.cancel()
        withAnimation { showRefreshFailedBanner = false }
    }

    // MARK: - Hub destinations (F6-H1)

    /// Builds the create-flow destination. Extracted from the inline `.navigationDestination(isPresented:)`
    /// closure for the same type-check-budget reason as `hubDestination`.
    @ViewBuilder
    private func createDestination(onCreated: @escaping () -> Void,
                                   popToFlowRoot: @escaping () -> Void,
                                   onChange: @escaping () -> Void) -> some View {
        // LT-3 part 1: on a successful create, `onCreated` refreshes the LIVE recognition union
        // (`ViewfinderModel.refreshRoster()`) so the new Click enters the contributing set for NEW captures
        // taken immediately after — without a camera-open / scene-active / restart. `refreshRoster()` also
        // reloads `ClickNameCache.shared` (the cold-start self-heal), so the Light Table stream chip /
        // RingNav host see the new Click's name at once too. The by-design half of LT-3 (existing photos'
        // frozen `contributingClickIDs` per ADR-0014) is untouched — this only affects captures taken
        // AFTER the create.
        CreateClickView(onCreated: onCreated,
                        // LT-3 double-fire fix: a DISTINCT onChange for the pushed ClickDetailView's
                        // rename/edit, NOT the create's `onCreated`. Previously `CreateClickView` passed
                        // `onCreated` as the detail's `onChange`, so a rename re-fired the create signal
                        // (`hub.createOnCreatedFired` logged a second time). This closure does the same
                        // refresh+reload a rename needs without firing the create-specific log line, so
                        // `hub.createOnCreatedFired` fires exactly once (at create) and a rename is its
                        // own event.
                        onChange: onChange,
                        // F6-H1: forward the pop-to-root closure so the ClickDetailView the create flow
                        // pushes can install it directly (custom @Environment values do not propagate
                        // through `.navigationDestination` destinations on iOS 17+ — see `popToRoot` in
                        // `body`). The create flow's ClickDetailView is constructed INSIDE
                        // `CreateClickView`, so the hub cannot wrap it at the call site; it must be
                        // threaded in.
                        popToFlowRoot: popToFlowRoot)
    }

    /// Builds the view for a `HubRoute` destination. Extracted from the inline `.navigationDestination`
    /// switch so each case's `.popToFlowRootAction(popToRoot)` wrap (the F6-H1 fix) is type-checked inside
    /// an explicit `@ViewBuilder` / `some View` budget instead of one giant switch expression.
    @ViewBuilder
    private func hubDestination(for route: HubRoute,
                                popToRoot: @escaping () -> Void,
                                rosterOnChange: @escaping () -> Void,
                                clickDetailOnChange: @escaping () -> Void) -> some View {
        switch route {
        case .family:
            RosterListView(
                store: model.store,
                pipeline: DefaultRecognitionPipeline(threshold: rosterMatchThreshold),
                rosterGeneration: accountGeneration,
                autoStartEnrolment: familyAutoEnrol,
                onChange: rosterOnChange)
                // F6-H1: install pop-to-root directly on the destination (custom @Environment values do
                // not propagate through `.navigationDestination` on iOS 17+ — see `popToRoot` in `body`).
                // This makes RosterListView's `.doneToFlowRoot()` read the real closure so the enrol home
                // screen's "Done" returns to the hub root.
                .popToFlowRootAction(popToRoot)
        case .click(let clickID):
            if let row = clicks.clicks.first(where: { $0.clickID == clickID }) {
                // No explicit `enrolledChildren` closure: ClickDetailView resolves the opt-in picker to
                // the injected `RosterAuthority.people` (the live, reinstall-HEALED list, #473) instead of
                // `model.store.all()` — a raw, UNOBSERVED snapshot that could read 0 people straight after
                // a reinstall until a re-navigation. The authority is in scope because the hub sheet
                // re-injects it (ViewfinderView), so the pushed detail resolves it. Recognition is
                // unaffected; this only feeds the picker.
                ClickDetailView(click: row,
                                decryptedName: clicks.displayName(forClick: clickID),
                                onChange: clickDetailOnChange)
                    // F6-H1: same as `.family` — install pop-to-root on the pushed ClickDetailView so its
                    // `.doneToFlowRoot()` reads the real closure (not the inert env default).
                    .popToFlowRootAction(popToRoot)
            }
        }
    }

}

/// Spinning refresh affordance for the hub toolbar — rotates continuously while `ClicksHubSyncCoordinator`
/// reports an in-flight bundle sync (foreground or manual tap).
private struct HubRefreshIcon: View {
    let isSyncing: Bool

    var body: some View {
        Image(systemName: "arrow.clockwise")
            .rotationEffect(.degrees(isSyncing ? 360 : 0))
            .animation(isSyncing ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default,
                       value: isSyncing)
    }
}

/// A louder, transient signal for a FAILED manual hub refresh — the K4-follow-up "attention-grabbing"
/// addition. Reuses `OfflineModeBanner`'s visual idiom (dark card, monochrome text, one blue action-ish
/// affordance) so this doesn't invent a second banner style, but it is its own type: it auto-dismisses
/// after a few seconds (a one-shot toast, not a sticky mode indicator) and carries different copy for a
/// different event (a refresh attempt failing, not "offline mode engaged").
private struct RefreshFailedBanner: View {
    /// Tuck the banner away early. The footer's quiet "Refresh failed" line (belt and suspenders) stays
    /// regardless — this only withdraws the loud overlay.
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
            Text(MyClicksHubView.refreshFailedCopy)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(14)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.18), lineWidth: 1))
        .padding(.horizontal, 16)
        .frame(maxWidth: 460)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

/// WHERE A CLICK SITS in the My Clicks hub right now — the verdict behind the Everywhere / place /
/// Checking / Unavailable sections. Pure and testable (like `HubScrollDecorationPolicy`), because the
/// grouping is the whole point of the hub and it used to over-claim: a Click with no placement yet was
/// reported as being at the wrong PLACE, which sent a debugging session hunting a geofence problem that
/// did not exist.
enum HubAvailability: Equatable {
    /// Unrestricted scope — applies anywhere, no place to be at.
    case everywhere
    /// Placed and the device is inside this premises now; the label is the pin the row shows.
    case atPlace(String)
    /// Actively recognising you here, but this premises has no name yet — so there is no pin to show.
    /// AVAILABLE, not dormant: recognition is genuinely live and a missing label must never suppress a
    /// true recognition state (AN10). The row renders as a normal available Click under a generic
    /// "Recognising here" section, carrying a name-the-place nudge so the label can be filled in.
    case recognisingHereUnnamed
    /// We do not KNOW yet — the placements have not arrived (cold hub open, mid-refresh). Neutral, not a
    /// verdict: the row still renders, quietly, and re-groups the moment placements land. Never claim a
    /// cause here; not knowing where a Click applies is not the same as being somewhere else.
    case checking
    /// Dormant, with the honest reason (the user's mute, no location fix, no held key, or wrong place).
    case unavailable(String)
}

/// The classification itself, split from the view so it can be tested without a `List`.
enum HubAvailabilityPolicy {
    static let mutedReason = "Turned off for this session"
    static let locationUnavailableReason = "We can't check your places right now"
    static let orphanedReason = "Re-join to recognise people here"
    /// The quiet caption a row wears while its placement is still resolving.
    static let checkingCaption = "Checking where this one applies"
    /// Stand-in for a premises whose own label is blank, so the DORMANT copy still reads as a sentence:
    /// "Not at this Click's place".
    ///
    /// CAREFUL, two ways:
    ///   1. `.checking` above must NEVER be folded back into this string. Sharing one constant between the
    ///      two would resurrect the original defect, where "we haven't checked yet" was rendered as "you
    ///      are not at the place."
    ///   2. This is the copy for a Click that is genuinely ELSEWHERE / dormant at an unnamed place
    ///      (`.outOfPremises` with a blank label) — NOT for one that is actively recognising there. A live
    ///      `.recognisingHere` at an unnamed place is AVAILABLE (`.recognisingHereUnnamed`), handled in
    ///      `classify` before the dormant fallback (AN10, Carl's ruling). A missing name demotes nothing
    ///      that is actually recognising; it only shapes the sentence for the truly-dormant case.
    static let unnamedPlace = "this Click's place"

    /// Classify one Click. `placement` is nil when the camera has not published placements yet;
    /// `isRecognising` is the live contributing set (a Click actively feeding recognition is, by
    /// definition, applicable right now — so it can be grouped before its placement lands).
    static func classify(placement: BackendRosterProvider.ClickPlacement?,
                         isMuted: Bool,
                         isRecognising: Bool) -> HubAvailability {
        // Mute always wins: it is the user's own choice this session, and it is true regardless of place.
        if isMuted { return .unavailable(mutedReason) }
        guard let placement else {
            // No placement yet. The ONLY thing we may infer is the live contributing set; anything else is
            // a guess, and a guess here reads to the user as a diagnosis.
            return isRecognising ? .everywhere : .checking
        }
        if placement.isUnrestricted { return .everywhere }
        if placement.isHere, let label = placement.premisesLabel { return .atPlace(label) }
        // AN10 (Carl's ruling, this session): recognition is genuinely LIVE here, but this premises has no
        // name, so there is no pin to group it under. A missing name must NOT demote a true recognition
        // state to Unavailable — the old behaviour fell through the `atPlace` guard (which needs a label)
        // straight into "Not at this Click's place", wrongly filing a Click that IS recognising you as
        // dormant. Show it as AVAILABLE instead: a generic "Recognising here", carrying a name-the-place
        // nudge in the hub. Only `.recognisingHere` earns this; the other here-reasons are honestly not
        // recognising anyone (muted, or no roster) and keep the dormant fallback below.
        if placement.isHere, placement.reason == .recognisingHere {
            return .recognisingHereUnnamed
        }
        switch placement.reason {
        case .locationUnavailable:
            return .unavailable(locationUnavailableReason)
        case .orphaned:
            return .unavailable(orphanedReason)
        case .outOfPremises, .recognisingHere, .mutedHere, .hereNoRoster:
            // Genuinely dormant — name the place when we have one. A live `.recognisingHere` at an unnamed
            // place is intercepted ABOVE as available (AN10); it is always `isHere`, so with a label it is
            // `.atPlace` and without one it is `.recognisingHereUnnamed` — it can never actually reach this
            // branch, but stays in the case list to keep the switch exhaustive. `.mutedHere` /
            // `.hereNoRoster` / `.outOfPremises` are the real occupants: honestly not recognising anyone
            // here, so the dormant place copy is the right fallback. Exhaustive on purpose: a new reason
            // must be classified deliberately, not silently blamed on the place.
            return .unavailable("Not at \(placement.premisesLabel ?? unnamedPlace)")
        }
    }
}

/// THE HUB ROW LIST (HIGH-1 + MED-1) — the actual `List` of Click rows, split out of `MyClicksHubView` so a
/// tick on the parent's `@ObservedObject model` that moved no row data can't rebuild it (the Light Table
/// `objectWillChange` relay is the live source of those; the per-camera-frame traffic moved off the model
/// entirely in AF99c). Grouped by availability (Everywhere / place / Unavailable / Waiting), not the old
/// Here / Not here now split.
private struct HubRowList: View, Equatable {
    /// The Clicks list + on-device name resolution — observed (low-frequency; republishes only on `load`).
    @ObservedObject var clicks: ClicksListModel
    /// The owed-approval counts behind the per-row badges — observed (low-frequency; republishes on `load`).
    @ObservedObject var counts: ActionableCountsModel
    /// The signed-in session — the per-row share control binds it. Stable for the hub's lifetime.
    @ObservedObject var session: AuthSessionModel

    let placements: [UUID: BackendRosterProvider.ClickPlacement]
    let recognisingIDs: Set<UUID>
    let mutedClickIDs: Set<UUID>
    let enrolledPeopleCount: Int

    let onToggleMute: (UUID) -> Void
    let onOpenClick: (UUID) -> Void
    let onOpenFamily: () -> Void
    let hubIsStale: Bool
    let hubLastSyncedAt: Date?
    let hubNeedsConnect: Bool
    /// True when the most recent manual/foreground sync attempt failed — drives the visible "refresh
    /// failed" footer row (fail-loud; the coordinator used to only log this).
    let hubRefreshFailed: Bool

    /// True while a pushed screen or the create flow covers this list — published into the environment as
    /// `\.surfaceIsCovered` so each row's Matrix rain pauses its clock.
    ///
    /// It MUST be a stored property that takes part in `==` below, not something read from the
    /// environment here: this view is wrapped in `.equatable()`, so a flag that does not move the view
    /// value would be short-circuited away and the rain would never learn it was covered.
    let isCovered: Bool

    /// X12 — true while the Hub `List` is mid-drag / decelerating (offset motion + ~0.2s idle arm).
    /// Pauses Matrix TimelineView schedules without swapping Canvas ↔ bitmap.
    @State private var listIsScrolling = false

    static func == (lhs: HubRowList, rhs: HubRowList) -> Bool {
        lhs.clicks === rhs.clicks
            && lhs.counts === rhs.counts
            && lhs.session === rhs.session
            && lhs.enrolledPeopleCount == rhs.enrolledPeopleCount
            && lhs.mutedClickIDs == rhs.mutedClickIDs
            && lhs.recognisingIDs == rhs.recognisingIDs
            && lhs.placements == rhs.placements
            && lhs.hubIsStale == rhs.hubIsStale
            && lhs.hubLastSyncedAt == rhs.hubLastSyncedAt
            && lhs.hubNeedsConnect == rhs.hubNeedsConnect
            && lhs.hubRefreshFailed == rhs.hubRefreshFailed
            && lhs.isCovered == rhs.isCovered
            && lhs.clicks.clicks == rhs.clicks.clicks
            && lhs.clicks.resolvedNames == rhs.clicks.resolvedNames
            && lhs.clicks.stashedPendingNames == rhs.clicks.stashedPendingNames
    }

    // MARK: - Grouping (Everywhere / place / Unavailable)

    private struct PlaceSection: Identifiable, Equatable {
        let label: String
        let clicks: [MyClickRow]
        var id: String { label }
    }

    private struct UnavailableEntry: Identifiable, Equatable {
        let row: MyClickRow
        let reason: String
        var id: UUID { row.clickID }
    }

    private var familyRow: MyClickRow? { clicks.clicks.first { $0.category == .family } }
    private var waitingToJoinClicks: [MyClickRow] { clicks.pendingClicks }

    /// Classify every active non-family Click into Everywhere, a place section, Checking, or Unavailable.
    /// Placement is the authority; mute always wins → Unavailable with a session caption.
    private var everywhereClicks: [MyClickRow] {
        clicks.activeClicks.filter { classify($0) == .everywhere }
    }

    private var placeSections: [PlaceSection] {
        var byLabel: [String: [MyClickRow]] = [:]
        for row in clicks.activeClicks {
            if case .atPlace(let label) = classify(row) {
                byLabel[label, default: []].append(row)
            }
        }
        return byLabel.keys.sorted().map { PlaceSection(label: $0, clicks: byLabel[$0]!) }
    }

    /// Rows whose placement has not arrived yet — shown QUIETLY in their own section, never hidden and
    /// never blamed on a place. They re-group into Everywhere / their place / Unavailable as soon as the
    /// camera publishes placements.
    private var checkingClicks: [MyClickRow] {
        clicks.activeClicks.filter { classify($0) == .checking }
    }

    /// Clicks actively recognising you at a place that has no name yet (AN10). Available — same coverage
    /// as a named place — under a generic "Recognising here" section, each row carrying a name-the-place
    /// nudge so the label can be filled in. A missing name never suppresses a true recognition state.
    private var recognisingHereUnnamedClicks: [MyClickRow] {
        clicks.activeClicks.filter { classify($0) == .recognisingHereUnnamed }
    }

    private var unavailableEntries: [UnavailableEntry] {
        clicks.activeClicks.compactMap { row in
            if case .unavailable(let reason) = classify(row) {
                return UnavailableEntry(row: row, reason: reason)
            }
            return nil
        }
    }

    /// The grouping verdict for one row. The rule itself lives in `HubAvailabilityPolicy` (pure, tested);
    /// this only supplies the three live inputs.
    private func classify(_ row: MyClickRow) -> HubAvailability {
        HubAvailabilityPolicy.classify(placement: placements[row.clickID],
                                       isMuted: mutedClickIDs.contains(row.clickID),
                                       isRecognising: recognisingIDs.contains(row.clickID))
    }

    private func isUnrestrictedScope(_ row: MyClickRow) -> Bool {
        placements[row.clickID]?.isUnrestricted ?? recognisingIDs.contains(row.clickID)
    }

    private static let everywhereEmptyCopy =
        "No Clicks are set to recognise people everywhere. Only your family will be recognised in photos until you add or enable one."

    var body: some View {
        listBody()
            .modifier(HubListScrollPhaseModifier(isScrolling: $listIsScrolling))
            // Pauses every row's Matrix clock while a pushed screen covers the list. Purely a pause —
            // when `isCovered` goes false again the schedules resume on their own, because the
            // TimelineView + Canvas identity was never torn down.
            .surfaceCovered(isCovered)
    }

    @ViewBuilder
    private func listBody() -> some View {
        List {
            if hubNeedsConnect {
                Section {
                    Text(MyClicksHubView.connectToLoadCopy)
                        .font(.footnote)
                        .onFrostedBackdrop()
                }
                .cardSurface()
            }

            if let family = familyRow {
                Section {
                    familyRowView(family)
                }
                .cardSurface()
            }

            Section {
                ForEach(everywhereClicks) { row in
                    clickRow(row, statusCaption: nil)
                }
                // Held back while anything is still Checking: "no Clicks recognise people everywhere" is a
                // VERDICT, and we have not finished resolving the rows that could contradict it. It appears
                // as soon as the placements land and the section is genuinely, knowably empty.
                if everywhereClicks.isEmpty, checkingClicks.isEmpty {
                    Text(Self.everywhereEmptyCopy)
                        .font(.footnote)
                        .onFrostedBackdrop()
                }
            } header: {
                Text("Everywhere")
                    .onFrostedBackdrop(.header)
            } footer: {
                // ALWAYS render the "last updated" line when we have a timestamp — it no longer hides
                // when a successful sync flips `hubIsStale` to false; that flip is exactly the case where
                // the footer should visibly update to "just now", not vanish. Staleness and a failed
                // manual refresh are secondary cues stacked underneath, not gates on visibility.
                VStack(alignment: .leading, spacing: 2) {
                    if let synced = hubLastSyncedAt {
                        HubLastUpdatedText(lastSynced: synced)
                    }
                    if hubRefreshFailed {
                        Text(MyClicksHubView.refreshFailedCopy)
                            .onFrostedBackdrop()
                    } else if hubIsStale {
                        Text(MyClicksHubView.staleSecondaryCopy).onFrostedBackdrop()
                    }
                    if let errorMessage = clicks.errorMessage {
                        Text(errorMessage).onFrostedBackdrop()
                    }
                }
            }
            .cardSurface()

            ForEach(placeSections) { section in
                Section {
                    ForEach(section.clicks) { row in
                        clickRow(row, statusCaption: nil)
                    }
                } header: {
                    Text(section.label)
                        .onFrostedBackdrop(.header)
                }
                .cardSurface()
            }

            // AN10: Clicks recognising you at an unnamed place. AVAILABLE — the row renders exactly like a
            // named-place row (`statusCaption: nil` keeps the full N/M · scope · role caption, so coverage
            // never shrinks below a named place), just under a generic "Recognising here" header with no
            // place name (there is none yet). Each row is followed by a gentle name-the-place nudge.
            if !recognisingHereUnnamedClicks.isEmpty {
                Section {
                    ForEach(recognisingHereUnnamedClicks) { row in
                        clickRow(row, statusCaption: nil)
                        nameThePlaceNudge(for: row)
                    }
                } header: {
                    Text(MyClicksHubView.recognisingHereUnnamedCaption)
                        .onFrostedBackdrop(.header)
                }
                .cardSurface()
            }

            // The LOADING MOMENT: placements have not arrived for these rows yet. They stay visible and
            // quiet under their own header — never hidden (the hub must not blink rows out mid-refresh),
            // and never filed under Unavailable, which would state a cause we have not established. They
            // move into Everywhere / their place / Unavailable the moment placements land.
            if !checkingClicks.isEmpty {
                Section {
                    ForEach(checkingClicks) { row in
                        clickRow(row, statusCaption: HubAvailabilityPolicy.checkingCaption)
                    }
                } header: {
                    Text("Checking")
                        .onFrostedBackdrop(.header)
                }
                .cardSurface()
            }

            if !unavailableEntries.isEmpty {
                Section {
                    ForEach(unavailableEntries) { entry in
                        clickRow(entry.row, statusCaption: entry.reason)
                    }
                } header: {
                    Text("Unavailable")
                        .onFrostedBackdrop(.header)
                }
                .cardSurface()
            }

            if !waitingToJoinClicks.isEmpty {
                Section {
                    ForEach(waitingToJoinClicks) { row in
                        waitingToJoinRow(row)
                    }
                } header: {
                    Text("Waiting to join")
                        .onFrostedBackdrop(.header)
                } footer: {
                    Text("You've asked to join the waiting ones. We'll open them once an admin lets you in.")
                        .onFrostedBackdrop()
                }
                .cardSurface()
            }
        }
        // X12: scroll phase via `HubListScrollPhaseModifier` (iOS 18 `onScrollGeometryChange` +
        // contentOffset KVO — NOT `onScrollPhaseChange`, which is silent on automatic List @1602).
        // Never a competing DragGesture (Fail @1595). Rain stays visible; `animates` pauses
        // TimelineView only while scrolling, resumes after ~0.2s idle. Reduce-Motion / permanent-
        // frozen callers still use the raster cache + prewarm path.
    }

    // MARK: - Rows

    /// One Click row. `statusCaption` REPLACES the usual scope caption when the row is not simply
    /// available — the Unavailable reason, or the neutral "still checking" line. Nil renders the normal
    /// recognised-count + scope caption. (Was `unavailableReason`; the Checking section passes a caption
    /// that is explicitly NOT an unavailability.)
    @ViewBuilder private func clickRow(_ row: MyClickRow,
                                       statusCaption: String?) -> some View {
        StreamingClickRowBackdrop(streamingEnabled: row.streamingEnabled,
                                  showMatrixRain: HubScrollDecorationPolicy.showsMatrixRain(
                                    streamingEnabled: row.streamingEnabled,
                                    isScrolling: listIsScrolling),
                                  seed: MatrixFlowView.clickSeed(for: row.clickID),
                                  motion: MyClicksHubView.rowMatrixMotion,
                                  animates: HubScrollDecorationPolicy.matrixAnimates(
                                    isScrolling: listIsScrolling)) {
            HStack(spacing: 12) {
                actionRail(for: row)

                Button {
                    onOpenClick(row.clickID)
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(clicks.displayName(forClick: row.clickID) ?? "")
                                    .font(.body)
                                Spacer(minLength: 0)
                                CountBadge(count: counts.total(forClick: row.clickID),
                                           isStale: counts.isStale)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            if let statusCaption {
                                Text(statusCaption)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                scopeCaption(for: row)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityIdentifier("hub-click-\(row.clickID.uuidString)")
    }

    /// AN10 — the name-the-place nudge beneath a `.recognisingHereUnnamed` row. A lightweight, additive,
    /// unobtrusive affordance: it does NOT try to re-plumb premises editing into the hub (the placement
    /// carries no premises id, and the hub holds no policy). It routes to the Click, where the Places
    /// section's existing inline editor (house mint-with-default / dashed-underline rename) fills in the
    /// name. A SOLID-underline call-to-action, not the dashed inline-edit affordance (house rule: dashed =
    /// edit-in-place, solid = tappable), tinted with `AccentColor` (the single blue action accent).
    @ViewBuilder private func nameThePlaceNudge(for row: MyClickRow) -> some View {
        Button {
            onOpenClick(row.clickID)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "mappin.slash")
                Text(MyClicksHubView.nameThePlaceNudge)
                    .underline()
                Spacer(minLength: 0)
            }
            .font(.caption)
            .foregroundStyle(Color.accentColor)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("hub-name-place-\(row.clickID.uuidString)")
        .accessibilityLabel("Name this Click's place")
        .accessibilityHint("Opens the Click so you can name the place it's recognising you at.")
    }

    /// Left rail: share (top) + eye (bottom) with thumb-friendly vertical separation. Family rows have no rail.
    @ViewBuilder private func actionRail(for row: MyClickRow) -> some View {
        VStack(spacing: 10) {
            ShareInviteButton(clickID: row.clickID,
                              clickName: clicks.displayName(forClick: row.clickID) ?? "your Click",
                              session: session)
            eyeToggle(for: row)
        }
        .frame(width: 28, height: 52)
    }

    /// The pinned My Family row. Unlike a Click row it carries no action rail, and its badge is the
    /// ACCOUNT-scoped co-guardian request count (`counts.coGuardianRequests`) rather than a Click-keyed
    /// total — the accept/decline inbox for those requests lives at the top of the `RosterListView` this
    /// row opens, so the badge is the drill-down cue that something is waiting in there.
    @ViewBuilder private func familyRowView(_ row: MyClickRow) -> some View {
        HStack(spacing: 12) {
            Button {
                onOpenFamily()
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ClicksListModel.familyClickDisplayName)
                            .font(.body)
                        Text("Your family · ^[\(enrolledPeopleCount) person](inflect: true)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    CountBadge(count: counts.coGuardianRequests, isStale: counts.isStale)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .accessibilityIdentifier("hub-family")
        .accessibilityLabel(MyClicksHubView.familyRowAccessibilityLabel(
            enrolledPeopleCount: enrolledPeopleCount,
            coGuardianRequests: counts.coGuardianRequests,
            isStale: counts.isStale))
    }

    @ViewBuilder private func waitingToJoinRow(_ row: MyClickRow) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "hourglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.tertiary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(clicks.displayName(forClick: row.clickID) ?? "")
                        .font(.body)
                        .foregroundStyle(.secondary)
                    Text("Waiting to join")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .overlay(Capsule().stroke(.secondary, lineWidth: 1))
                }
                Text("\(ClickDetailView.categoryLabel(row.category)) · waiting for an admin to let you in")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .opacity(0.6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hub-waiting-\(row.clickID.uuidString)")
        .accessibilityHint("Waiting to join. You'll be able to open this Click once an admin lets you in.")
    }

    @ViewBuilder private func eyeToggle(for row: MyClickRow) -> some View {
        let muted = mutedClickIDs.contains(row.clickID)
        Button {
            onToggleMute(row.clickID)
        } label: {
            Image(systemName: muted ? "eye.slash" : "eye")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .frame(width: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(muted ? "Muted for this session. Tap to un-mute."
                                  : "On. Tap to mute for this session.")
    }

    /// Line 2 for available rows: N/M then face · globe (everywhere) or place icon (place-gated),
    /// then optional role glyphs (admin · photographer) for the signed-in member on this Click.
    @ViewBuilder private func scopeCaption(for row: MyClickRow) -> some View {
        HStack(spacing: 4) {
            Text(recognisedRatioLabel(for: row))
            Image(systemName: "face.smiling")
            Text("·")
            Image(systemName: isUnrestrictedScope(row) ? "globe" : "mappin.and.ellipse")
            hubRoleGlyphs(for: row)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    /// Compact role indicators on the meta line — `is_admin` then `can_capture`, matching hub card style.
    /// No explicit font: the glyphs INHERIT the `.caption` set on the whole `scopeCaption` HStack, so they
    /// match the other icons in the row (face.smiling, globe/mappin) exactly. The old `.font(.system(size:
    /// 10))` overrides rendered these two at roughly half the others' size — the K25 mismatch.
    @ViewBuilder private func hubRoleGlyphs(for row: MyClickRow) -> some View {
        if row.isAdmin {
            Image(systemName: "person.fill.checkmark")
                .accessibilityLabel("Admin")
        }
        if row.canCapture {
            Image(systemName: "viewfinder")
                .accessibilityLabel("Photographer")
        }
    }

    private func recognisedRatioLabel(for row: MyClickRow) -> String {
        let mine = row.myRecognised
        guard let total = row.recognisedTotal else {
            return "\(mine)"
        }
        return "\(mine)/\(total)"
    }
}

/// Refreshes only the relative-time footer once per minute. The Hub's `List` and rows remain outside this
/// timeline so scrolling never inherits an animation-rate invalidation clock.
private struct HubLastUpdatedText: View {
    let lastSynced: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            Text(MyClicksHubView.lastUpdatedCopy(lastSynced: lastSynced, relativeTo: timeline.date))
                .onFrostedBackdrop()
        }
    }
}

/// The per-row Apple share control (item 19) — SF Symbol `square.and.arrow.up`. Always visible and functional
/// for every member — anyone can share an invite; admin still gates admission. Reuses `InviteLinks.shareMessage`
/// so the hub and the detail screen share one message.
private struct ShareInviteButton: View {
    let clickID: UUID
    let clickName: String
    @ObservedObject var session: AuthSessionModel

    @State private var minting = false
    @State private var shareMessage: String?
    @State private var failure: String?

    var body: some View {
        Button {
            mintAndShare()
        } label: {
            if minting {
                ProgressView()
            } else {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 16, weight: .medium))
            }
        }
        .buttonStyle(.plain)
        .disabled(minting)
        .accessibilityLabel("Share an invite to \(clickName)")
        // The system share sheet, presented once a token is minted and the message is ready.
        .sheet(isPresented: Binding(get: { shareMessage != nil },
                                    set: { if !$0 { shareMessage = nil } })) {
            if let message = shareMessage {
                ActivityShareSheet(items: [message])
            }
        }
        .alert("Couldn't make an invite",
               isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    /// Mint an invite token then build the share message and present the share sheet. The
    /// inviter name is sealed under the Click group key best-effort (server-blind, migration 0027); a
    /// seal failure simply omits it. Fail-loud on the mint itself.
    private func mintAndShare() {
        guard !minting else { return }
        minting = true
        Task {
            do {
                let inviterCiphertext = await sealInviterNameBase64()
                let token = try await Backend.api.createInvite(
                    clickID: clickID, inviterNameCiphertextBase64: inviterCiphertext)
                Haptics.tap()
                await MainActor.run {
                    shareMessage = InviteLinks.shareMessage(token: token, clickName: clickName,
                                                            inviterName: myDisplayName)
                    minting = false
                }
            } catch {
                await MainActor.run {
                    failure = "Couldn't make an invite right now. Try again in a moment."
                    minting = false
                }
            }
        }
    }

    private var myDisplayName: String? {
        guard let accountID = session.accountID else { return nil }
        return AppSettings.storedDisplayName(forAccount: accountID) ?? AccountProvisioner.defaultDisplayName
    }

    private func sealInviterNameBase64() async -> String? {
        guard let accountID = session.accountID else { return nil }
        let myName = AppSettings.storedDisplayName(forAccount: accountID) ?? AccountProvisioner.defaultDisplayName
        guard let sealed = try? await Backend.crypto.sealInviterName(myName, forClick: clickID) else { return nil }
        return sealed.base64EncodedString()
    }
}

/// A thin `UIActivityViewController` bridge — the system share sheet for the invite message. `ShareLink`
/// needs a build-time-known item; the hub's share is minted at tap time, so a UIKit activity sheet over
/// the freshly-minted message is the clean fit.
private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
