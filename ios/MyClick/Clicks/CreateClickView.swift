import SwiftUI

/// Create a Click (Plan 2): pick a category preset — School or Peer cohort — and on the tap we
/// mint the Click immediately with a sensible default name and land on its detail to rename
/// inline — never a blank form (the house rule). Monochrome; the selected/affordance state reads
/// via shape and weight, never colour.
///
/// **No Family preset.** The account's family Click is established at onboarding
/// (`AccountProvisioner.ensureFirstClick` mints "My family"); a second family-category Click is
/// semantically broken — `create_click` has no family-uniqueness guard, and `ClickDetailView`
/// hides Leave for any family Click, so a second one could be neither left nor meaningfully
/// managed. So the picker offers only the Clicks a user legitimately creates more of.
///
/// **The home (family) Click is untouched.** Creating a new (non-family) Click must NOT change which
/// Click self-enrolment opts into, so this flow deliberately does not call
/// `AppSettings.storeHomeClickID` — the home-Click stamp stays put. (Recognition reads the
/// premises-scoped union of all can_capture Clicks automatically; it never read this stamp.)
struct CreateClickView: View {
    /// Called after a Click is minted so the list reloads to include it.
    var onCreated: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    /// The minted Click we then push detail for (set on a successful create).
    @State private var created: CreatedClick?
    @State private var isCreating = false
    @State private var createFailure: String?

    /// A category preset with its plain founder-voice description of what the preset means.
    private struct Preset: Identifiable {
        let category: ClickCategory
        let title: String
        let blurb: String
        var id: String { category.rawValue }
    }

    private let presets: [Preset] = [
        Preset(category: .school, title: "School",
               blurb: "Admins and chosen staff take photos; everyone else just opts their people in. The safe shape for a big group."),
        Preset(category: .peer, title: "Peer cohort",
               blurb: "Every adult member can take photos — a class parents' group or a team, where the grown-ups all share."),
    ]

    var body: some View {
        List {
            Section {
                ForEach(presets) { preset in
                    Button {
                        pick(preset.category)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preset.title)
                                .font(.headline)
                            Text(preset.blurb)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isCreating)
                }
            } header: {
                Text("What kind of Click?")
                    .onFrostedBackdrop(.header)
            } footer: {
                Text("You can rename it on the next screen — we'll give it a starter name so there's never a blank form.")
                    .onFrostedBackdrop()
            }
            .cardSurface()
        }
        .translucentCardList()
        .navigationTitle("New Click")
        .navigationBarTitleDisplayMode(.inline)
        // On a successful create, push straight to the new Click's detail so the user renames inline.
        .navigationDestination(item: $created) { c in
            ClickDetailView(clickID: c.id, name: c.name, category: c.category,
                            isAdmin: true, memberCount: 1, onChange: onCreated)
        }
        // A failed create fails loud (no silent fallback): nothing was minted and we say so.
        .alert("Couldn't create your Click",
               isPresented: Binding(get: { createFailure != nil },
                                    set: { if !$0 { createFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(createFailure ?? "")
        }
    }

    /// Mint-with-default, then push detail. Does NOT stamp the active Click (see the type doc).
    ///
    /// Creation goes through `AccountProvisioner.createClickEstablishingGroupKey` — the SAME
    /// shared path onboarding uses — so the new Click is never crypto-inert. It both calls
    /// `create_click` AND distributes the creator's group key v1 (wrapped under our own identity
    /// key); without that second step the Click would have a `group_key_version` row but no
    /// `group_key_wrap`, and later admitting a member would fail closed ("no group key to
    /// distribute"). The helper deliberately does not stamp the active Click, preserving this
    /// flow's "recognition context untouched" rule.
    private func pick(_ category: ClickCategory) {
        guard !isCreating else { return }
        Haptics.tap()
        let defaultName = Self.defaultName(for: category)
        isCreating = true
        Task {
            defer { isCreating = false }
            do {
                // We need the signed-in account id (the sole initial member + group-key wrap
                // target). Fail loud rather than silently mint a keyless Click if it's missing.
                guard let accountID = await Backend.auth.currentAccountID() else {
                    createFailure = "We couldn't confirm your account. Sign in again and try once more."
                    return
                }
                let clickID = try await Backend.provisioner.createClickEstablishingGroupKey(
                    name: defaultName, category: category, accountID: accountID)
                onCreated()   // let the list pick it up underneath
                // F9b live-update: reload the shared name cache so the Light Table stream chip /
                // RingNav host see the new Click's name without a relaunch, regardless of which
                // caller's `onCreated` runs. Idempotent + cheap.
                Task { await ClickNameCache.shared.load() }
                created = CreatedClick(id: clickID, name: defaultName, category: category)
            } catch {
                createFailure = "Something went wrong creating your Click. Check your connection and try again."
            }
        }
    }

    /// A sensible starter name per category — the user renames it inline on the detail screen.
    /// The picker only ever offers School and Peer cohort (no Family preset — the family Click is
    /// established at onboarding), so `.family` is unreachable here; it falls through to the
    /// generic "New Click" rather than ever minting a "family"-named Click from this flow.
    static func defaultName(for category: ClickCategory) -> String {
        switch category {
        case .school: return "New school Click"
        case .peer:   return "New Click"
        case .family: return "New Click"
        }
    }

    /// The minted Click we navigate to. `Identifiable` + `Hashable` so it drives
    /// `navigationDestination(item:)`.
    private struct CreatedClick: Identifiable, Hashable {
        let id: UUID
        let name: String
        let category: ClickCategory
    }
}
