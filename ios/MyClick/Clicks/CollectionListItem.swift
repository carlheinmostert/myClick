import SwiftUI

/// The shared **List-Item Pattern** behind every sub-collection on `ClickDetailView` (Recognised
/// people, Members, Places, Pending members, Pending approvals). One reusable pair so the screen reads
/// as ONE consistent pattern instead of five hand-rolled `Section`s:
///
///   * `CollectionRow` — the **call-site row (A)**: a leading icon, the plural entity name with its
///     count in square brackets ("Places [3]") styled to stand out (the styled name IS the header — no
///     separate `Section` header above it), the collection's one-line description INSIDE the row's card
///     (not floating below), an optional rollup attention badge (the count of sub-items needing action),
///     and a trailing chevron that drills into the subscreen.
///   * `CollectionSubscreen` — the **subscreen scaffold (B)**: an app-bar title = the entity name (never
///     repeated below the bar), an optional "Add …" action pinned to the TOP of the list, then the
///     individual entity rows. No collection description here — it lives only at the call-site row.
///
/// Monochrome throughout (state via words + weight, never colour — house rule); the ONE sanctioned
/// colour exception is the count/attention badge (`CountBadge`, white-on-red — Apple's notification
/// convention). Both halves work in either orientation (plain `List` rows).
///
/// These are presentation scaffolds only: they own no model and run no actions. Each collection wires
/// its own data + actions through them, so no behaviour moves into this file.

// MARK: - A. The call-site collection row

/// The call-site row for one sub-collection on `ClickDetailView`. Renders the styled "Name [count]"
/// title (the header), the description inside the dark card, a rollup attention badge, and a chevron —
/// and drills into `destination` on tap. The whole row is its own `Section` (no header) so the styled
/// title carries the heading weight itself.
struct CollectionRow<Destination: View>: View {
    /// The SF Symbol for the leading icon.
    let systemImage: String
    /// The plural entity name, e.g. "Places", "Members", "Recognised people".
    let pluralName: String
    /// The number of items in the collection — shown in square brackets after the name. `nil` while the
    /// count is still loading (the brackets are omitted rather than showing a misleading "[0]").
    let count: Int?
    /// The collection's one-line description, shown inside the row's card under the title.
    let description: String
    /// The rollup attention count — how many sub-items need action. `0` shows no badge (the badge view
    /// renders nothing for a non-positive count).
    var attentionCount: Int = 0
    /// The subscreen this row drills into.
    @ViewBuilder var destination: () -> Destination

    var body: some View {
        Section {
            NavigationLink {
                destination()
            } label: {
                HStack(spacing: 12) {
                    // White-on-grey on the card plate: `translucentCardList()` pins `.tint` to
                    // `CardSurfacePalette.panel`, so any button whose style FOLLOWS that tint (`.automatic`,
                    // `.borderless`) reads as dark grey on the dark panel. An explicit `Color.accentColor`
                    // FILL is not affected — it still paints blue, which is why
                    // `StableProminentButtonStyle` is the legible house action style here (and why its own
                    // notes record a device-observed blue flicker, not a grey one). Match the title —
                    // `.primary` under the forced dark colorScheme renders white.
                    Image(systemName: systemImage)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            // The styled name IS the header — title weight, so it stands out without a
                            // separate Section header above the row.
                            Text(titleWithCount)
                                .font(.headline)
                                .foregroundStyle(.primary)
                            // The rollup attention badge: the count of sub-items in this collection that
                            // need action. Nothing for 0 (CountBadge self-hides). The ONE sanctioned
                            // colour in the otherwise-monochrome UI.
                            CountBadge(count: attentionCount)
                        }
                        // The description sits INSIDE the card (under the title), not floating below the
                        // row as a Section footer would.
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                }
                .padding(.vertical, 2)
            }
        }
        // Each Section inside a `translucentCardList()` carries its own frosted plate (#456) so the
        // card-transparency slider visibly fades it; applied centrally here so every call-site row gets it.
        .cardSurface()
    }

    /// "Name [count]" — the count in square brackets when known, just the name while loading.
    private var titleWithCount: String {
        guard let count else { return pluralName }
        return "\(pluralName) [\(count)]"
    }
}

// MARK: - B. The subscreen scaffold

/// The subscreen scaffold drilled into from a `CollectionRow`. A full-space grouped `List`: an optional
/// "Add …" action at the TOP, then `content` (the collection's individual rows). The app-bar title is
/// the entity name; it is NEVER repeated below the bar (no header inside the list). No collection
/// description here — that lives only on the call-site row.
///
/// `addAction` is optional: an action-queue collection (Pending members / Pending approvals) passes
/// `nil` and shows no add affordance. When present, the add row is a single white `Label` button at the
/// top (never-blank-forms — the action mints / opens, it is not a form).
struct CollectionSubscreen<Content: View>: View {
    /// The app-bar title — the entity name.
    let title: String
    /// The "Add …" affordance pinned to the top, or `nil` for an action-queue with no add.
    var addLabel: String? = nil
    var addSystemImage: String = "plus"
    var addAction: (() -> Void)? = nil
    /// True while an add is in flight, to disable the affordance (one at a time).
    var addDisabled: Bool = false
    /// The collection's individual entity rows.
    @ViewBuilder var content: () -> Content

    var body: some View {
        List {
            // ADD-AT-TOP (never the bottom): a single white-on-grey button. Shown only when an add action exists.
            if let addLabel, let addAction {
                Section {
                    Button {
                        addAction()
                    } label: {
                        Label(addLabel, systemImage: addSystemImage)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // `.plain`, NOT `.borderless`: borderless inherits the nav-bar `.tint`
                    // (`CardSurfacePalette.panel`) and renders dark grey on the dark panel.
                    .buttonStyle(.plain)
                    .disabled(addDisabled)
                    .padding(.vertical, 2)
                }
                .cardSurface()
            }
            content()
        }
        .translucentCardList()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // White title on the frosted card backdrop — `.translucentCardList()` pins `.toolbarColorScheme(.light)`
        // (panel-grey chrome), which reads dark-on-dark whenever the LIVE camera frame behind the bar is
        // dark. The no-frame case is the opposite and is not the reason for this override: with no frame,
        // `FrostedViewfinderBackdrop` falls back to its LIGHT `noFrameSurface` grey (white 0.62), which is
        // exactly when panel-grey chrome reads best. Since the backdrop is whatever the camera happens to
        // be pointed at, a fixed panel-grey cannot be safe on it — so pin the title to white here.
        .toolbarColorScheme(.dark, for: .navigationBar)
        // DONE-TO-ROOT (#4): every Click sub-collection (Members, Recognised people, Places) drills in
        // through this one scaffold and so sits two+ levels deep — inherit the express "Done" that pops the
        // whole stack back to the flow root here, so each subscreen gets it without hand-rolling a toolbar.
        // Self-hiding when no flow host installed the action (a rig / preview).
        .doneToFlowRoot()
    }
}

// MARK: - Per-item attention badge (subscreen rows)

/// The per-item attention badge for a subscreen row — usually "1" (this item needs action). A thin
/// alias over the shared `CountBadge` so call sites read intent ("this row needs you") rather than
/// "render a count". Self-hides for a non-positive count, exactly like `CountBadge`.
struct ItemAttentionBadge: View {
    var count: Int = 1
    var body: some View { CountBadge(count: count) }
}
