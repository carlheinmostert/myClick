import SwiftUI
import RecognitionKit

/// The Clicks browse list (Plan 2) — the screen behind the viewfinder's Clicks chip. Lists the
/// caller's REAL Clicks (their family Click is implicit plumbing and is filtered out — Clicks UX
/// pass item 2), each row carrying name, category + member count, an "Admin" marker, and pills of
/// the caller's own people opted into that Click (item 5). An "Add a Click" entry pinned to the TOP
/// pushes the create flow (item 7). Mirrors RosterListView in structure + house style: a single
/// `List`, monochrome (state via words/weight/shape, never colour), founder-voice copy honest about
/// what this slice does and doesn't do.
struct ClicksListView: View {
    @StateObject private var model: ClicksListModel
    /// The per-(person, Click) exposure rows that drive each row's "my people" pills (item 5). Loaded
    /// alongside the Clicks; fail-soft (a blip leaves the pills absent, never blanks the list).
    @StateObject private var exposure: PeopleExposureModel

    /// The injected single roster publisher (Phase 1 RosterAuthority). The opt-in picker's source of
    /// enrolled people: `roster.people` is the live, reinstall-HEALED list (#473 server-rehydrate), so the
    /// "Bring someone in" picker no longer shows an EMPTY roster right after a reinstall — the bug fix.
    /// Recognition is unaffected; this only feeds the picker.
    @EnvironmentObject private var roster: RosterAuthority

    /// An EXPLICIT enrolled-children override, or `nil` to read the injected `roster.people`. Production
    /// passes `nil` (so the picker reads the live, reinstall-healed authority); a DEBUG rig / test passes a
    /// seeded closure to render the picker camera-less without an authority in the environment.
    private let enrolledChildrenOverride: (() -> [EnrolledPerson])?

    /// The resolved source threaded down to each `ClickDetailView`: the explicit override when one was
    /// passed, else the injected authority's published people (the bug fix). Read in `body` (an instance
    /// member can't be a parameter default, which is exactly why the old `RosterStore.production().all()`
    /// default — a fresh, NOT reinstall-healed store — was the bug).
    private var enrolledChildren: () -> [EnrolledPerson] {
        if let enrolledChildrenOverride { return enrolledChildrenOverride }
        return { roster.people }
    }

    /// A change-stamp from the owner (`ViewfinderModel.localRosterGeneration`) that bumps whenever the
    /// DEBUG multi-account switcher swaps the active account — the SAME signal `RosterListView` observes.
    /// The list (and its exposure pills) re-load on every change, so a switched-in account sees ITS OWN
    /// Clicks promptly instead of the previous account's stale/empty list for several seconds. In a
    /// production / single-account build this is a constant 0 (the active account never changes), so the
    /// list behaves exactly as before — it loads only on `.task`/`.refreshable`.
    let accountGeneration: Int

    @MainActor
    init(accountGeneration: Int = 0,
         enrolledChildren: (() -> [EnrolledPerson])? = nil) {
        _model = StateObject(wrappedValue: ClicksListModel())
        _exposure = StateObject(wrappedValue: PeopleExposureModel())
        self.accountGeneration = accountGeneration
        self.enrolledChildrenOverride = enrolledChildren
    }

    #if DEBUG
    /// Seed the view with a preconstructed model — used by the camera-less Clicks browse rig to
    /// render the real list against a fake `ClicksReadApi` (production lacks `list_my_clicks`, so
    /// the live list can't fetch real data on the sim). DEBUG-only; the production init is untouched.
    /// `exposure` is injectable too so the rig can seed the "my people" pills.
    @MainActor
    init(model: ClicksListModel,
         exposure: PeopleExposureModel? = nil,
         accountGeneration: Int = 0,
         enrolledChildren: (() -> [EnrolledPerson])? = nil) {
        _model = StateObject(wrappedValue: model)
        _exposure = StateObject(wrappedValue: exposure ?? PeopleExposureModel())
        self.accountGeneration = accountGeneration
        self.enrolledChildrenOverride = enrolledChildren
    }
    #endif

    /// The openable rows: the caller's REAL Clicks they are an ACTIVE member of. The family Click is
    /// implicit plumbing (it is just the crypto recognition home — enrolment already auto-adds people
    /// to it), so it is never a manageable row here (item 2). The model owns the active/pending split
    /// so the count, the rows, and the empty state all agree.
    private var activeClicks: [MyClickRow] { model.activeClicks }

    /// The "Awaiting approval" rows: REAL Clicks the caller has only ASKED to join (state `pending`).
    /// These are NON-OPENABLE — the caller holds no group key, so opening the detail would error or
    /// show a locked screen. They appear so you can see you applied (Carl's feedback #2).
    private var pendingClicks: [MyClickRow] { model.pendingClicks }

    var body: some View {
        List {
            // NOTE: the co-guardian accept inbox (#339, `GuardianshipRequestsSection`) used to mount HERE.
            // It moved to the top of My Family (`RosterListView`) — this screen was replaced in production
            // by `MyClicksHubView`, so the inbox was reachable only from the DEBUG browse rig and the
            // accept half of the two-sided co-guardian consent flow had no route in the shipping app.
            // Do not re-add it here: the inbox has exactly one mount, asserted by
            // `CoGuardianInboxPlacementTests`.

            // ADD A CLICK — pinned to the TOP, the same height as a Click row (item 7). A plain row
            // label (the + glyph + "Add a Click"), NOT an oversized dashed card. It pushes the create flow.
            Section {
                NavigationLink {
                    CreateClickView(onCreated: { Task { await reload() } })
                } label: {
                    Label("Add a Click", systemImage: "plus")
                        .font(.body)
                }
                .accessibilityIdentifier("new-click")
                .accessibilityLabel("Add a Click")
            }
            .cardSurface()

            Section {
                if activeClicks.isEmpty && pendingClicks.isEmpty {
                    // Honest empty state — does NOT promise camera behaviour this slice doesn't deliver.
                    // (The family Click isn't counted here — it's implicit plumbing, not a circle to manage.)
                    Text("No Clicks yet. Add a class or organization Click to start a shared circle.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(activeClicks) { row in
                        NavigationLink {
                            // The Click name is E2EE at rest (migration 0023); the list model resolves
                            // it on-device. Hand the DECRYPTED name to the detail screen so its rename
                            // field shows the real name, never the server placeholder.
                            ClickDetailView(click: row,
                                            decryptedName: model.displayName(forClick: row.clickID),
                                            onChange: { Task { await reload() } },
                                            enrolledChildren: enrolledChildren)
                        } label: {
                            clickRow(row)
                        }
                    }
                }
            } footer: {
                // Surface a load error here as a non-blocking secondary line (fail loud, don't blank).
                if let errorMessage = model.errorMessage {
                    Text(errorMessage)
                        .onFrostedBackdrop()
                }
            }
            .cardSurface()

            // AWAITING APPROVAL — Clicks you asked to join but an admin hasn't let you in yet
            // (Carl's feedback #2). Its own section so the "Waiting" copy reads as a group, not a stray
            // row. Each row is NON-OPENABLE: a plain (non-NavigationLink) row, so a tap goes nowhere and
            // no member-only RPC is ever called for a Click you hold no key to. Omitted entirely when
            // you have no pending requests, so it never adds noise.
            if !pendingClicks.isEmpty {
                Section {
                    ForEach(pendingClicks) { row in
                        pendingClickRow(row)
                    }
                } header: {
                    Text("Awaiting approval")
                        .onFrostedBackdrop(.header)
                } footer: {
                    Text("You've asked to join these. We'll open them once an admin lets you in.")
                        .onFrostedBackdrop()
                }
                .cardSurface()
            }
        }
        .translucentCardList()
        .navigationTitle("Clicks")
        .task { await reload() }
        .refreshable { await reload() }
        // When the DEBUG switcher swaps the active account, the owner bumps the generation. Re-load the
        // Clicks list AND its exposure pills promptly, so a switched-in account sees its own Clicks at
        // once — no stale/empty window showing the previous account's list. A no-op in a single-account
        // build (the value never changes).
        .onChange(of: accountGeneration) { _, _ in
            Task { await reload() }
        }
    }

    /// Load both reads together — the Clicks list and the people-exposure map — so a row's pills
    /// arrive with the row. Both are independent, so they run concurrently.
    private func reload() async {
        async let clicks: Void = model.load()
        async let exposureRows: Void = exposure.load()
        _ = await (clicks, exposureRows)
    }

    /// One Click row: the name, a secondary caption with the category + inflected member count, an
    /// "Admin" marker (text/weight, not colour) when the caller admins it, and the "my people" pills
    /// (item 5) — a pill per one of the caller's own people opted into this Click, or a calm
    /// "No one of yours here yet" when none.
    @ViewBuilder private func clickRow(_ row: MyClickRow) -> some View {
        StreamingClickRowBackdrop(streamingEnabled: row.streamingEnabled,
                                  seed: MatrixFlowView.clickSeed(for: row.clickID),
                                  motion: .frozen(at: 0)) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        // The Click name is E2EE at rest (migration 0023); the model resolves it on-device
                        // (decrypt-or-family). A name that didn't resolve (fail-closed) shows no text rather
                        // than a leaked placeholder.
                        Text(model.displayName(forClick: row.clickID) ?? "")
                            .font(.body)
                        if row.isAdmin {
                            Text("Admin")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .overlay(Capsule().stroke(.secondary, lineWidth: 1))
                        }
                    }
                    Text("\(ClickDetailView.categoryLabel(row.category)) · ^[\(row.memberCount) member](inflect: true)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                myPeoplePills(forClick: row.clickID)
            }
        }
    }

    /// A pending ("Awaiting approval") row: a Click you've asked to join but aren't admitted to yet.
    /// Deliberately NOT a `NavigationLink` — you hold no group key, so the detail screen would be empty
    /// or error. Instead the row shows the neutral id-stub name (you can't see the real name as a
    /// non-member — fail-closed), an "Awaiting approval" marker (text/weight, not colour, matching the
    /// "Admin" marker house style), the category, and a calm one-liner so it reads as "you applied,
    /// you're waiting", not "this is broken". It calls no member-only RPC and pushes nothing.
    @ViewBuilder private func pendingClickRow(_ row: MyClickRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                // Pending Click: link-carried name when stashed at join, else honest kind title — never
                // a raw id fragment or another person's name.
                Text(model.displayName(forClick: row.clickID) ?? "")
                    .font(.body)
                    .foregroundStyle(.secondary)
                Text("Awaiting approval")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .overlay(Capsule().stroke(.secondary, lineWidth: 1))
            }
            Text("\(ClickDetailView.categoryLabel(row.category)) · waiting for an admin to let you in")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        // No tap target, no chevron — this row goes nowhere on purpose. An accessible trait tells
        // VoiceOver it's a static status row, not a button.
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pending-click-\(row.clickID.uuidString)")
        .accessibilityHint("Awaiting approval. You'll be able to open this Click once an admin lets you in.")
    }

    /// Item 5: the caller's own people opted into THIS Click, as pills (name + in/pending). A calm
    /// "No one of yours here yet" when they've shared nobody. Real Clicks only (this whole view is).
    @ViewBuilder private func myPeoplePills(forClick clickID: UUID) -> some View {
        let people = exposure.people(inClick: clickID)
        if people.isEmpty {
            // Only assert the empty state once the exposure read has resolved, so it doesn't flash
            // before the first load (the map is empty while unloaded too).
            if exposure.hasLoaded {
                ExposureEmptyNote(text: "No one of yours here yet")
            }
        } else {
            ExposurePillWrap {
                ForEach(people) { person in
                    // The person name is E2EE at rest (migration 0020); the model resolves it on-device
                    // (decrypt-or-local). A name that didn't resolve (fail-closed) shows no text rather
                    // than a leaked placeholder.
                    ExposurePill(label: exposure.displayName(forPersonID: person.personID) ?? "",
                                 status: person.optinState == .approved ? .in : .pending)
                }
            }
        }
    }
}

/// A simple wrapping row of pills that flows onto multiple lines as needed — used by both exposure
/// surfaces. `Layout`-based so it works in both orientations and at any Dynamic Type size without a
/// fixed column count. Monochrome; it only arranges its children (the chips carry all the styling).
struct ExposurePillWrap: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.replacingUnspecifiedDimensions().width
        let rows = arrange(subviews: subviews, maxWidth: maxWidth)
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } +
            spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: maxWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize,
                       subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews: subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let size = subviews[item.index].sizeThatFits(.unspecified)
                subviews[item.index].place(at: CGPoint(x: x, y: y),
                                           anchor: .topLeading,
                                           proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    /// Greedy line-break: pack chips left-to-right, wrapping when the next would overflow `maxWidth`.
    private func arrange(subviews: Subviews, maxWidth: CGFloat) -> [RowLayout] {
        var rows: [RowLayout] = []
        var current = RowLayout()
        var x: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                rows.append(current)
                current = RowLayout()
                x = 0
            }
            current.items.append((index: index, width: size.width))
            current.height = max(current.height, size.height)
            x += size.width + spacing
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }

    private struct RowLayout {
        var items: [(index: Int, width: CGFloat)] = []
        var height: CGFloat = 0
    }
}
