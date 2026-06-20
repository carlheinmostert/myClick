import SwiftUI
import RecognitionKit

/// The Clicks browse list (Plan 2) — the screen behind the viewfinder's Clicks chip. Lists the
/// caller's Clicks (name, category + member count, an "Admin" marker), offers a "New Click"
/// entry that pushes the create flow, and pushes each row to its detail. Mirrors RosterListView
/// in structure + house style: a single `List`, monochrome (state via words/weight, never
/// colour), founder-voice copy honest about what this slice does and doesn't do.
struct ClicksListView: View {
    @StateObject private var model: ClicksListModel

    /// The guardian's enrolled children — forwarded to each `ClickDetailView` so its "Bring a child
    /// in" opt-in picker reads the ACTIVE account's roster. The viewfinder hands in the SHARED
    /// `RosterStore` (the one the DEBUG account switcher repoints), so an added account's picker shows
    /// its own children, not the legacy account's. Defaults to the live local roster, which is what a
    /// single-account production build resolves to anyway — the same `roster.json` the shared store reads.
    private let enrolledChildren: () -> [EnrolledPerson]

    init(enrolledChildren: @escaping () -> [EnrolledPerson] = { RosterStore.production().all() }) {
        _model = StateObject(wrappedValue: ClicksListModel())
        self.enrolledChildren = enrolledChildren
    }

    #if DEBUG
    /// Seed the view with a preconstructed model — used by the camera-less Clicks browse rig to
    /// render the real list against a fake `ClicksReadApi` (production lacks `list_my_clicks`, so
    /// the live list can't fetch real data on the sim). DEBUG-only; the production init is untouched.
    init(model: ClicksListModel,
         enrolledChildren: @escaping () -> [EnrolledPerson] = { RosterStore.production().all() }) {
        _model = StateObject(wrappedValue: model)
        self.enrolledChildren = enrolledChildren
    }
    #endif

    var body: some View {
        List {
            Section {
                if model.isEmpty {
                    // Honest empty state — does NOT promise camera behaviour this slice doesn't deliver.
                    Text("No Clicks yet. Your family is your first one — create a class or school Click to start a shared circle.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.clicks) { row in
                        NavigationLink {
                            ClickDetailView(click: row,
                                            onChange: { Task { await model.load() } },
                                            enrolledChildren: enrolledChildren)
                        } label: {
                            clickRow(row)
                        }
                    }
                }
            }

            // CREATE entry — the dashed-capsule "New Click" affordance, styled like RosterListView's
            // addALookChip (monochrome, dashed stroke carries the affordance, never colour).
            Section {
                NavigationLink {
                    CreateClickView(onCreated: { Task { await model.load() } })
                } label: {
                    Label("New Click", systemImage: "plus")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .padding(.vertical, 6).padding(.horizontal, 12)
                        .overlay(
                            Capsule().stroke(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                                .foregroundStyle(.secondary)
                        )
                }
                .accessibilityIdentifier("new-click")
                .accessibilityLabel("New Click")
            } footer: {
                // Surface a load error here as a non-blocking secondary line (fail loud, don't blank).
                if let errorMessage = model.errorMessage {
                    Text(errorMessage)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Clicks")
        .task { await model.load() }
        .refreshable { await model.load() }
    }

    /// One Click row: the name, a secondary caption with the category + inflected member count,
    /// and an "Admin" marker (text/weight, not colour) when the caller admins it.
    @ViewBuilder private func clickRow(_ row: MyClickRow) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.name)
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
    }
}
