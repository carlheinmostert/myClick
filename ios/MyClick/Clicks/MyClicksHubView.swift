import SwiftUI
import UIKit
import RecognitionKit

/// THE MY CLICKS HUB (item 19) — the single scrollable home for everything Clicks, presented as a sheet
/// from the viewfinder's "My Clicks" button. It REPLACES the old contributing-Clicks dropdown, the
/// standalone "Manage all your Clicks" screen (`ClicksListView`), and the separate "My Family" viewfinder
/// button — folding all three into one list.
///
/// ## What it shows
///
/// A pinned title bar ("My Clicks" + a "+ Add a Click" button top-right that opens `CreateClickView`), then
/// every Click the account is in, grouped by RECOGNITION STATUS:
///   * **Recognising here** — the Clicks contributing to the live camera union right now (the same set the
///     old dropdown listed), MINUS any the user has muted this session;
///   * **Not currently recognised** — every other active Click (out of premises, no people, or muted),
///     plus the dimmed "waiting to join" rows for Clicks the user only ASKED to join.
///
/// Each ACTIVE row carries: an eye toggle (eye = recognising; eye-off = a SESSION-ONLY mute that actually
/// suppresses that Click's recognition — wired through `ViewfinderModel.toggleMute` → the union); the
/// people count; an owed-approvals BADGE on Clicks the user ADMINS (pendingAdmits + pendingApprovals from
/// `my_actionable_counts()`, independent of recognition status); Apple's share control to share an invite;
/// and a tap that OPENS the Click (`ClickDetailView`).
///
/// **The family Click is a special row** (item 19): private (no share, no social badge), its count is the
/// account's enrolled people, and tapping it opens the EXISTING My Family roster page (`RosterListView`, to
/// enrol) — hardwired. **Waiting-to-join rows** are dimmed + action-free (no badge/eye/share) with a
/// "waiting to join" note.
///
/// The hub stays in lockstep with the camera: the eye glyph reads `model.mutedClickIDs` + the live
/// contributing set, and a toggle re-runs the union immediately. Monochrome throughout (state via
/// words/weight/shape, never colour — house rule).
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

    /// True when the `.family` route was opened by a Click's "Enrol someone new" link (vs the family row
    /// tap) — it ARMS enrolment on the pushed `RosterListView` so the user lands ready to enrol. Reset
    /// whenever the route changes so a later plain family-row tap never inherits the armed state.
    @State private var familyAutoEnrol = false

    @MainActor
    init(model: ViewfinderModel,
         session: AuthSessionModel,
         counts: ActionableCountsModel,
         rosterMatchThreshold: Double,
         accountGeneration: Int = 0) {
        self.model = model
        self.session = session
        self.counts = counts
        self.rosterMatchThreshold = rosterMatchThreshold
        self.accountGeneration = accountGeneration
    }

    // MARK: - Derived groupings

    /// Per-Click PLACEMENT (item #3), keyed by Click id — the live "Here vs Elsewhere" + premises-label
    /// signal the camera computed for every active non-family Click, served straight off the viewfinder
    /// model. A Click absent here (placements empty, or a Click the union didn't evaluate) falls back to
    /// the contributing set below, so the hub never blanks.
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

    var body: some View {
        // PERF (HIGH-1 + MED-1): take VALUE snapshots of the live recognition state ONCE here, then hand
        // them to an `.equatable()` child row list. `displayImage` republishes per camera frame (~15–30 Hz)
        // and `ViewfinderModel` also forwards the Light Table's `objectWillChange`, so the hub — which holds
        // `@ObservedObject model` for the live mute/placement data it genuinely needs — is invalidated at
        // frame rate. The child compares these snapshots by value (`HubRowList: Equatable`); a pure
        // `displayImage` tick leaves them all equal, so the expensive List body (the rows, the per-Click
        // groupings, the placement dictionary) is SKIPPED and only recomputes on a real data change (a mute,
        // a placement refresh, a Clicks/counts reload). The frosted backdrop tracks the camera through the
        // injected `LiveFrameStore` (see `.translucentCardList()` below) — NOT through this body — so the
        // live feed stays smooth while the hub stops re-rendering at framerate.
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
                })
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
            .enrolNewDependentAction {
                familyAutoEnrol = true
                showCreate = false
                path = [.family]
            }
            // The frosted backdrop reads the injected `LiveFrameStore` (NOT `model.displayImage`) so the hub
            // body no longer touches the per-frame published frame — that's what lets the `.equatable()` child
            // above skip its body on a frame tick. The store is re-injected onto this sheet by ViewfinderView,
            // and resolves to the SAME obscured display frame the Light Table floats over.
            .translucentCardList()
            .navigationTitle("My Clicks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The "+ Add a Click" labelled button, pinned to the title bar top-right (item 19).
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showCreate = true
                    } label: {
                        Label("Add a Click", systemImage: "plus")
                    }
                    .accessibilityIdentifier("hub-add-click")
                    .accessibilityLabel("Add a Click")
                }
                ToolbarItem(placement: .topBarLeading) {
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
        // Freshness (§8): recompute the social counts whenever the hub returns to the foreground.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await counts.load() } }
        }
        .onChange(of: accountGeneration) { _, _ in Task { await reload() } }
    }

    /// Load the Clicks list + the owed-approval counts together (independent reads, run concurrently).
    /// Freshness §8 moment 2: the surface appearing refreshes both.
    private func reload() async {
        async let list: Void = clicks.load()
        async let owed: Void = counts.load()
        _ = await (list, owed)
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

/// THE HUB ROW LIST (HIGH-1 + MED-1) — the actual `List` of Click rows, split out of `MyClicksHubView` so a
/// per-camera-frame `displayImage` tick on the parent's `@ObservedObject model` can't rebuild it. It takes
/// VALUE snapshots of the live recognition state (the placement map, the recognising/muted id sets, the
/// enrolled-people count) and is `Equatable` over them; the parent wraps it in `.equatable()`, so when the
/// only thing that changed since the last body pass was the camera frame, SwiftUI compares these snapshots,
/// finds them all equal, and SKIPS this body entirely. It still re-renders on a REAL data change — either a
/// snapshot differs (a mute/placement refresh) or one of the two low-frequency models it OBSERVES
/// (`clicks` / `counts`, which only republish on load) fires. Those two are `@ObservedObject` here on
/// purpose: their invalidation bypasses the `Equatable` short-circuit, so a Clicks-list reload or an
/// owed-count refresh always repaints, while the high-frequency `model` is reduced to plain values that
/// can't.
private struct HubRowList: View, Equatable {
    /// The Clicks list + on-device name resolution — observed (low-frequency; republishes only on `load`).
    @ObservedObject var clicks: ClicksListModel
    /// The owed-approval counts behind the per-row badges — observed (low-frequency; republishes on `load`).
    @ObservedObject var counts: ActionableCountsModel
    /// The signed-in session — the per-row share control binds it. Stable for the hub's lifetime.
    @ObservedObject var session: AuthSessionModel

    /// VALUE snapshot of the per-Click placements, keyed by id — computed ONCE by the parent (MED-1) and
    /// handed down, so `isHere`/`placeMarker` index a ready dictionary instead of rebuilding it per row.
    let placements: [UUID: BackendRosterProvider.ClickPlacement]
    /// VALUE snapshot of the recognising (contributing) id set — the HERE fallback when a row has no placement.
    let recognisingIDs: Set<UUID>
    /// VALUE snapshot of the session-mute id set — drives the eye glyph; a mute flip changes this set, which
    /// (unlike a frame tick) makes the `Equatable` comparison differ and correctly repaints.
    let mutedClickIDs: Set<UUID>
    /// VALUE snapshot of the account's enrolled-people count — the family row's "people count" (item 19).
    let enrolledPeopleCount: Int

    /// Flip a Click's session mute (calls back into `ViewfinderModel.toggleMute` on the parent).
    let onToggleMute: (UUID) -> Void
    /// Open a Click's detail screen (appends to the parent's navigation path).
    let onOpenClick: (UUID) -> Void
    /// Open the family / My Family roster (enrol) page (appends to the parent's navigation path).
    let onOpenFamily: () -> Void

    /// EQUATABILITY (the whole point): compare ONLY the value snapshots + the stable identity of the observed
    /// models. The closures are intentionally NOT compared — they capture fresh parent state each body pass
    /// and so always differ, which would defeat the short-circuit. They're safe to ignore: each just forwards
    /// to live parent state at call time, so a "stale" closure still does the right thing. `clicks`/`counts`
    /// identity is compared via `===` (same object throughout the hub's life) — their CONTENT changes drive
    /// repaints through `@ObservedObject`, not through this `==`.
    static func == (lhs: HubRowList, rhs: HubRowList) -> Bool {
        lhs.clicks === rhs.clicks
            && lhs.counts === rhs.counts
            && lhs.session === rhs.session
            && lhs.enrolledPeopleCount == rhs.enrolledPeopleCount
            && lhs.mutedClickIDs == rhs.mutedClickIDs
            && lhs.recognisingIDs == rhs.recognisingIDs
            && lhs.placements == rhs.placements
            // The Clicks list itself is part of what we render — compare it so a reload that swaps the array
            // (same model object) still repaints even if the observed-object tick were ever coalesced away.
            && lhs.clicks.clicks == rhs.clicks.clicks
            // F9: the ASYNC-resolved names are what the rows actually DISPLAY, and they land in a SECOND
            // publish (`resolveNames()`) that fires AFTER `clicks` is already set — so at that point
            // `clicks.clicks` is equal on both sides and, without this line, `==` returns true and the
            // `.equatable()` wrapper SWALLOWS the repaint, leaving every row's name blank. Comparing the
            // resolved-name map makes the name arrival a real difference, so the rows repaint once the
            // on-device decrypt fills them in. (Names decrypt fine; this is purely a display-refresh gate.)
            && lhs.clicks.resolvedNames == rhs.clicks.resolvedNames
    }

    // MARK: - Derived groupings (value snapshots → plain computed locals, no per-frame stream)

    /// Is this Click "Here" right now? Placement is the authority; absent one, fall back to "contributing ⇒
    /// here." A muted-but-here Click STAYS here (mute is a separate axis). Indexes the prebuilt map (MED-1).
    private func isHere(_ row: MyClickRow) -> Bool {
        if let placement = placements[row.clickID] { return placement.isHere }
        return recognisingIDs.contains(row.clickID)
    }

    private var familyRow: MyClickRow? { clicks.clicks.first { $0.category == .family } }
    private var hereClicks: [MyClickRow] { clicks.activeClicks.filter { isHere($0) } }
    private var elsewhereClicks: [MyClickRow] { clicks.activeClicks.filter { !isHere($0) } }
    private var waitingToJoinClicks: [MyClickRow] { clicks.pendingClicks }

    var body: some View {
        List {
            // HERE — the family row pins to the top of this group (it's the enrol home and is always
            // present), then each Click that's HERE right now: at one of its places, or always-on
            // (Anywhere), including ones you've muted this session (shown muted, still here). Two
            // sibling Sections, NOT nested — nested Sections in a List are a SwiftUI limitation, so
            // each placement group is its own top-level Section.
            Section {
                if let family = familyRow {
                    familyRowView(family)
                }
                ForEach(hereClicks) { row in
                    clickRow(row, here: true)
                }
                if familyRow == nil && hereClicks.isEmpty {
                    // Honest, calm empty line — never alarming (the everyone-blurred state).
                    Text("No Clicks are at one of their places right now.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Here")
                    .onFrostedBackdrop(.header)
            } footer: {
                if let errorMessage = clicks.errorMessage {
                    Text(errorMessage).onFrostedBackdrop()
                }
            }
            .cardSurface()

            // NOT HERE NOW — every other active Click: placed somewhere, but you're not at its place
            // right now (the row names WHERE it would light up), then the dimmed waiting-to-join rows.
            // Omitted entirely when there's nothing here.
            if !elsewhereClicks.isEmpty || !waitingToJoinClicks.isEmpty {
                Section {
                    ForEach(elsewhereClicks) { row in
                        clickRow(row, here: false)
                    }
                    ForEach(waitingToJoinClicks) { row in
                        waitingToJoinRow(row)
                    }
                } header: {
                    Text("Not here now")
                        .onFrostedBackdrop(.header)
                } footer: {
                    if !waitingToJoinClicks.isEmpty {
                        Text("You've asked to join the waiting ones. We'll open them once an admin lets you in.")
                            .onFrostedBackdrop()
                    }
                }
                .cardSurface()
            }
        }
    }

    // MARK: - Rows

    /// One openable Click row: the mute toggle, a tappable name + place/people area (opens
    /// `ClickDetailView`), the owed-approvals badge (admin Clicks only), and the share control (admin
    /// Clicks only). Plain row, NOT a `NavigationLink`, so the mute + share buttons keep their own taps;
    /// the name area drives the programmatic route. `here` drives the place marker on the caption line.
    @ViewBuilder private func clickRow(_ row: MyClickRow, here: Bool) -> some View {
        StreamingClickRowBackdrop(streamingEnabled: row.streamingEnabled,
                                  seed: MatrixFlowView.clickSeed(for: row.clickID)) {
            HStack(spacing: 12) {
                // MUTE TOGGLE — eye = recognising; eye-off = a session mute that actually suppresses this
                // Click's recognition (your choice, separate from whether you're at its place). An independent
                // button (its own hit target).
                eyeToggle(for: row, here: here)

                // The tappable open area — name + caption. Only THIS region opens the Click, so the controls
                // either side stay independently tappable. A trailing chevron signals the affordance.
                Button {
                    onOpenClick(row.clickID)
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(clicks.displayName(forClick: row.clickID) ?? "")
                                    .font(.body)
                                if row.isAdmin { adminMarker }
                            }
                            // "N of M" recognised faces (item #2) + the place marker (item #3) on one caption
                            // line. The counts come straight off the two integers on the row — no decrypt on
                            // the card. The place marker is a pin (the active premises name) when the Click is
                            // at a place, or an "Anywhere" caution when it's unrestricted.
                            HStack(spacing: 6) {
                                Text(recognisedCountLabel(for: row))
                                placeMarker(for: row)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // OWED-APPROVALS BADGE — admin Clicks only, independent of recognition status (§6.1).
                owedBadge(forClick: row.clickID)

                // APPLE SHARE — admin Clicks only (sharing an invite is admin-gated). Mints a token on demand,
                // then hands it to the system share sheet.
                if row.isAdmin {
                    ShareInviteButton(clickID: row.clickID,
                                      clickName: clicks.displayName(forClick: row.clickID) ?? "your Click",
                                      session: session)
                }
            }
        }
        .accessibilityIdentifier("hub-click-\(row.clickID.uuidString)")
    }

    /// THE FAMILY ROW (item 19) — private: no share, no social badge. Its people count is the account's
    /// enrolled people, and tapping the name area opens the EXISTING My Family roster page to enrol. It
    /// keeps an eye toggle, since the family Click is part of the recognition union like any other.
    @ViewBuilder private func familyRowView(_ row: MyClickRow) -> some View {
        HStack(spacing: 12) {
            eyeToggle(for: row, here: isHere(row))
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
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // No badge, no share — the family Click is private plumbing (item 19).
        }
        .accessibilityIdentifier("hub-family")
        .accessibilityLabel("My Family. \(enrolledPeopleCount) enrolled. Opens your family to enrol.")
    }

    /// A dimmed, ACTION-FREE "waiting to join" row (item 19): a Click the user asked to join but an admin
    /// hasn't admitted. No eye, no badge, no share, no tap target — it holds no group key, so opening it
    /// would error. The neutral id-stub name (the model serves it for a pending Click), a "Waiting to
    /// join" marker, and a calm caption.
    @ViewBuilder private func waitingToJoinRow(_ row: MyClickRow) -> some View {
        HStack(spacing: 12) {
            // A muted placeholder where the eye would be, so the rows align — but no control.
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

    // MARK: - Row pieces

    /// THE MUTE TOGGLE — your manual on/off, SEPARATE from whether you're at the Click's place (item #3).
    /// Eye = recognising (un-muted); eye-off = muted this session, which actually suppresses recognition. A
    /// tap calls `onToggleMute` → `ViewfinderModel.toggleMute`, which re-runs the union so the change is live
    /// on the camera at once. Session-only + non-destructive. Mute is YOUR choice; it does not move the row
    /// out of "Here" — a muted-but-here Click stays in the Here section, shown muted. Reads the value-snapshot
    /// `mutedClickIDs` (NOT the live model), so the glyph stays correct without re-coupling to the per-frame
    /// stream — a mute flip updates the snapshot, which repaints this list.
    @ViewBuilder private func eyeToggle(for row: MyClickRow, here: Bool) -> some View {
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
                                  : (here ? "On. Recognising here. Tap to mute for this session."
                                          : "On, but not at this Click's place right now. Tap to mute for this session."))
    }

    /// "N of M" recognised-faces label (item #2) — N of the people in this Click I recognise (my own
    /// opted-in people), of M the Click recognises in total. Both come straight off the two server-blind
    /// integers on the row (`myRecognised` / `recognisedTotal`); NO decrypt on the card. When M is
    /// unavailable (the caller is a non-member guardian, so the server withheld the roster size — item #2)
    /// the label shows N only ("N you recognise"), honest about not knowing the whole. N == 0 with M
    /// present reads "0 of M".
    private func recognisedCountLabel(for row: MyClickRow) -> String {
        let mine = row.myRecognised
        guard let total = row.recognisedTotal else {
            // M withheld (non-member guardian). Show N alone — never imply a total we weren't given.
            return "^[\(mine) person](inflect: true) you recognise"
        }
        return "\(mine) of \(total) recognised"
    }

    /// The place marker on a row's caption line (item #3): a PIN with the active premises name when the
    /// Click is at a place now (or names WHERE it would light up when it's "Not here now"), or an
    /// "Anywhere" caution when the Click is unrestricted (always-on, the warned case). Nothing when there's
    /// no placement signal yet (placements not loaded) — the row just shows the count. Indexes the prebuilt
    /// `placements` map (MED-1) instead of rebuilding a dictionary per row.
    @ViewBuilder private func placeMarker(for row: MyClickRow) -> some View {
        if let placement = placements[row.clickID] {
            if placement.isUnrestricted {
                // Unrestricted ⇒ applies everywhere. A cautionary marker, not a place — the stark-warning
                // case (CLAUDE.md: unrestricted Clicks allowed "with a stark warning").
                Label("Anywhere", systemImage: "exclamationmark.triangle")
                    .labelStyle(.titleAndIcon)
            } else if let label = placement.premisesLabel {
                // At (or bound to) a named place ⇒ a pin + the premises name.
                Label(label, systemImage: "mappin.and.ellipse")
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
            } else if !placement.isHere {
                // Placed but dormant with no resolvable label (e.g. we can't check the places this pass) —
                // an honest, calm "not here now" rather than a misleading place name.
                Label("Not here now", systemImage: "mappin.slash")
                    .labelStyle(.titleAndIcon)
            }
        }
    }

    /// The owed-approvals badge for an admin Click (§6.1) — a small pill of the summed pending count,
    /// independent of recognition status. Absent when the total is zero (and not stale). Renders the shared
    /// white-on-red `CountBadge` (#362b — count badges are the sanctioned exception to the monochrome rule);
    /// it dims to a hollow red outline when the count is last-known-stale (§9) so the user reads it as
    /// remembered, not fresh.
    @ViewBuilder private func owedBadge(forClick clickID: UUID) -> some View {
        CountBadge(count: counts.total(forClick: clickID), isStale: counts.isStale)
    }

    /// The "Admin" marker — text/weight, not colour (matches the manage-screen house style).
    private var adminMarker: some View {
        Text("Admin")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .overlay(Capsule().stroke(.secondary, lineWidth: 1))
    }
}

/// The per-row Apple share control (item 19) — SF Symbol `square.and.arrow.up`. Sharing an invite is
/// admin-gated and requires minting a token first (`create_invite`), so this control mints on demand on
/// the first tap, then presents the system share sheet with the same two-link invite message the Click
/// detail's "Share invite" uses. Fail-loud: a failed mint surfaces a brief message and leaves the control
/// ready to retry. Reuses `InviteLinks.shareMessage` so the hub and the detail screen share one message.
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

    /// Mint an invite token (admin-gated) then build the share message and present the share sheet. The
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
