import SwiftUI

/// The two admin-only ACTION QUEUES through the shared List-Item Pattern: **Pending members** (accounts
/// who joined by invite and are waiting to be let in) and **Pending approvals** (people a guardian asked
/// to bring into the Click). Both are action-queues, so the pattern is applied with the same shape:
///
///   * the call-site row shows only WHEN NON-EMPTY (a "[0]" queue is noise) — a rollup attention badge =
///     the pending count, since every item is an action the admin owes;
///   * the subscreen has NO "Add" (you don't add to a queue) — each row carries an approve/admit action
///     (and, for approvals, reject), plus a per-item attention badge;
///   * crypto/RPC behaviour is untouched — the existing models do all the work.
///
/// Monochrome (state via words/weight); the badges are the sanctioned white-on-red exception. Both
/// orientations. Not `private` so the DEBUG rigs can mount the subscreens with seeded models.

// MARK: - Pending members

/// Call-site row for the admit queue. Owns the model, loads on appear, renders NOTHING until there's at
/// least one pending member (show-when-non-empty); the badge surfaces the count.
struct PendingMembersRow: View {
    let clickID: UUID
    /// Called after a successful admit so the parent list can reload its member count.
    var onAdmitted: () -> Void = {}

    @StateObject private var model: PendingMembersModel

    init(clickID: UUID, onAdmitted: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.onAdmitted = onAdmitted
        _model = StateObject(wrappedValue: PendingMembersModel(clickID: clickID))
    }

    #if DEBUG
    init(clickID: UUID, model: PendingMembersModel, onAdmitted: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.onAdmitted = onAdmitted
        _model = StateObject(wrappedValue: model)
    }
    #endif

    var body: some View {
        // ALWAYS VISIBLE (Carl: I never asked for these to hide when empty): the admin always sees the
        // "Pending members [n]" row, including [0], so the queue is a permanent, predictable place to look —
        // not a row that appears and vanishes. The count and attention badge still reflect the live number.
        CollectionRow(
            systemImage: "person.badge.clock",
            pluralName: "Pending members",
            count: model.count,
            description: "Accounts that joined by invite and are waiting to be let in. Admitting hands them the key so they can take part.",
            attentionCount: model.count
        ) {
            PendingMembersSubscreen(clickID: clickID, onAdmitted: onAdmitted, model: model)
        }
        .task { await model.load() }
    }
}

/// The admit-queue subscreen: no "Add" (you don't add to a queue), each row is a waiting account with a
/// per-item attention badge + an Admit button. Admitting runs the existing distribute-then-admit
/// orchestration (PROTOCOL.md §6.2), unchanged.
struct PendingMembersSubscreen: View {
    let clickID: UUID
    var onAdmitted: () -> Void = {}
    @ObservedObject var model: PendingMembersModel

    var body: some View {
        CollectionSubscreen(title: "Pending members") {
            Section {
                switch model.state {
                case .loading:
                    HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                        Button("Try again") { Task { await model.load() } }
                    }
                case .loaded(let rows):
                    if rows.isEmpty {
                        Text("No one's waiting to join right now.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        ForEach(rows) { member in
                            pendingRow(member)
                        }
                    }
                }
            } footer: {
                Text("Admitting hands them the key so they can take part. Until then they're waiting — they can't see this Click's roster.")
                    .font(.caption)
            }
            .cardSurface()
        }
        .task { await model.load() }
        .alert("Couldn't admit them",
               isPresented: Binding(get: { model.admitFailure != nil },
                                    set: { if !$0 { model.admitFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.admitFailure ?? "")
        }
    }

    /// One pending account: a per-item attention badge, the member's REAL decrypted name (#3) with the
    /// id-stub as a secondary handle, and an Admit button (a spinner while its own admit is in flight).
    @ViewBuilder private func pendingRow(_ member: PendingMemberRow) -> some View {
        let isAdmittingThis = model.admitting == member.accountID
        let name = model.displayName(forAccount: member.accountID)
        HStack(spacing: 12) {
            ItemAttentionBadge()
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? "New member").font(.body)
                Text("ID \(Self.shortID(member.accountID))")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if isAdmittingThis {
                ProgressView()
            } else {
                Button("Admit") {
                    Task {
                        await model.admit(member.accountID)
                        if model.admitFailure == nil { onAdmitted() }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(model.admitting != nil)
            }
        }
    }

    /// A short, honest stand-in for a member's name: the first block of the account UUID. Enough to tell
    /// two rows apart without inventing a name.
    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}

// MARK: - Pending approvals

/// Call-site row for the opt-in approval queue. Owns the model, loads on appear, renders NOTHING until
/// there's at least one pending approval; the badge surfaces the count.
struct PendingApprovalsRow: View {
    let clickID: UUID
    /// Called after a successful approve / reject so the parent list can reload its member count.
    var onChanged: () -> Void = {}

    @StateObject private var model: PendingApprovalsModel

    init(clickID: UUID, onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: PendingApprovalsModel(clickID: clickID))
    }

    #if DEBUG
    init(clickID: UUID, model: PendingApprovalsModel, onChanged: @escaping () -> Void = {}) {
        self.clickID = clickID
        self.onChanged = onChanged
        _model = StateObject(wrappedValue: model)
    }
    #endif

    var body: some View {
        // ALWAYS VISIBLE (Carl: never asked for these to hide when empty): the admin always sees "Pending
        // approvals [n]", including [0]. This is also what makes a fresh opt-in visibly land — the row is
        // already on screen, so when an opt-in mints an approval the count ticks 0 -> 1 in place, instead of
        // the row having to first appear from nothing.
        CollectionRow(
            systemImage: "checkmark.seal",
            pluralName: "Pending approvals",
            count: model.count,
            description: "People a guardian has asked to bring into this Click. Approving adds them to its recognition — only members can recognise them.",
            attentionCount: model.count
        ) {
            PendingApprovalsSubscreen(clickID: clickID, onChanged: onChanged, model: model)
        }
        .task { await model.load() }
    }
}

/// The approval-queue subscreen: no "Add", each row is a waiting opt-in with a per-item attention badge +
/// Approve / Reject. Both run the existing approve/reject RPCs, unchanged (the #338 success-confirmation
/// banner is kept).
struct PendingApprovalsSubscreen: View {
    let clickID: UUID
    var onChanged: () -> Void = {}
    @ObservedObject var model: PendingApprovalsModel

    var body: some View {
        CollectionSubscreen(title: "Pending approvals") {
            Section {
                switch model.state {
                case .loading:
                    HStack { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                        Button("Try again") { Task { await model.load() } }
                    }
                case .loaded(let rows):
                    // #338: a brief, visible confirmation that the last approve/reject took. Auto-clears.
                    if let confirmation = model.actionConfirmation {
                        Text(confirmation)
                            .font(.callout).foregroundStyle(.secondary)
                            .task(id: confirmation) {
                                try? await Task.sleep(nanoseconds: 3_000_000_000)
                                model.actionConfirmation = nil
                            }
                    }
                    if rows.isEmpty {
                        Text("No one's waiting for approval right now.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        ForEach(rows, id: \.optinID) { row in
                            approvalRow(row)
                        }
                    }
                }
            } footer: {
                Text("Approving adds this person to the Click's recognition — only members can recognise them, and the server can't read any of it.")
                    .font(.caption)
            }
            .cardSurface()
        }
        .task { await model.load() }
        .alert("Couldn't update that",
               isPresented: Binding(get: { model.actionFailure != nil },
                                    set: { if !$0 { model.actionFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.actionFailure ?? "")
        }
    }

    /// One pending opt-in: a per-item attention badge, the person's real name + Approve / Reject. While
    /// ANY action is in flight every row's buttons disable (one at a time), so a double-tap can't race.
    @ViewBuilder private func approvalRow(_ row: PendingApprovalRow) -> some View {
        let isWorkingThis = model.working == row.optinID
        HStack(spacing: 12) {
            ItemAttentionBadge()
            VStack(alignment: .leading, spacing: 2) {
                // The person's name is E2EE at rest; the model decrypts it on-device. Fail-closed to a
                // neutral placeholder (never "child" — a recognised person isn't always a child).
                Text(model.displayName(forOptin: row.optinID) ?? "Name not set yet").font(.body)
                Text("Asked to join").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if isWorkingThis {
                ProgressView()
            } else {
                Button("Reject", role: .destructive) {
                    Task { await model.reject(row.optinID); if model.actionFailure == nil { onChanged() } }
                }
                .lineLimit(1)
                .fixedSize()
                .buttonStyle(.bordered)
                .disabled(model.working != nil)
                Button("Approve") {
                    Task { await model.approve(row.optinID); if model.actionFailure == nil { onChanged() } }
                }
                .lineLimit(1)
                .fixedSize()
                .buttonStyle(.borderedProminent)
                .tint(.primary)
                .disabled(model.working != nil)
            }
        }
    }
}
