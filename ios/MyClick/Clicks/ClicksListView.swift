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

    /// The guardian's enrolled children — forwarded to each `ClickDetailView` so its "Bring someone
    /// in" opt-in picker reads the ACTIVE account's roster. The viewfinder hands in the SHARED
    /// `RosterStore` (the one the DEBUG account switcher repoints), so an added account's picker shows
    /// its own people, not the legacy account's. Defaults to the live local roster, which is what a
    /// single-account production build resolves to anyway — the same `roster.json` the shared store reads.
    private let enrolledChildren: () -> [EnrolledPerson]

    @MainActor
    init(enrolledChildren: @escaping () -> [EnrolledPerson] = { RosterStore.production().all() }) {
        _model = StateObject(wrappedValue: ClicksListModel())
        _exposure = StateObject(wrappedValue: PeopleExposureModel())
        self.enrolledChildren = enrolledChildren
    }

    #if DEBUG
    /// Seed the view with a preconstructed model — used by the camera-less Clicks browse rig to
    /// render the real list against a fake `ClicksReadApi` (production lacks `list_my_clicks`, so
    /// the live list can't fetch real data on the sim). DEBUG-only; the production init is untouched.
    /// `exposure` is injectable too so the rig can seed the "my people" pills.
    @MainActor
    init(model: ClicksListModel,
         exposure: PeopleExposureModel? = nil,
         enrolledChildren: @escaping () -> [EnrolledPerson] = { RosterStore.production().all() }) {
        _model = StateObject(wrappedValue: model)
        _exposure = StateObject(wrappedValue: exposure ?? PeopleExposureModel())
        self.enrolledChildren = enrolledChildren
    }
    #endif

    /// The Clicks shown as manageable rows: the caller's REAL Clicks only. The family Click is
    /// implicit plumbing (it is just the crypto recognition home — enrolment already auto-adds people
    /// to it), so it is never a manageable row here (item 2). Filtered in one place so the count,
    /// the rows, and the empty state all agree.
    private var visibleClicks: [MyClickRow] {
        model.clicks.filter { $0.category != .family }
    }

    var body: some View {
        List {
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

            Section {
                if visibleClicks.isEmpty {
                    // Honest empty state — does NOT promise camera behaviour this slice doesn't deliver.
                    // (The family Click isn't counted here — it's implicit plumbing, not a circle to manage.)
                    Text("No Clicks yet. Add a class or school Click to start a shared circle.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(visibleClicks) { row in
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
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Clicks")
        .task { await reload() }
        .refreshable { await reload() }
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
