import SwiftUI

/// The two admin-only APPROVAL flows — **pending members** (accounts who joined by invite and are
/// waiting to be let in) and **pending approvals** (people a guardian asked to bring into the Click) —
/// now render INLINE inside the lists where those records live, NOT as two separate drill-in queues on
/// the Click detail page:
///
///   * a waiting member appears at the TOP of the **Members** subscreen, each row carrying **Approve** /
///     **Reject** (Approve runs the admit/distribute orchestration under the hood);
///   * a waiting opt-in appears at the TOP of the **Recognised people** subscreen, each row carrying
///     **Approve** / **Reject**;
///   * the pending count becomes the **attention badge** on each call-site row, so a Click still shows
///     "Recognised people [4]" with a badge when something's waiting — you just approve it inside.
///
/// This file owns the two reusable per-item rows (`PendingMemberApprovalRow` /
/// `PendingApprovalApprovalRow`) that those lists embed, plus the two subscreens the DEBUG visual rigs
/// still mount in isolation. The models (`PendingMembersModel` / `PendingApprovalsModel`) and their RPC
/// wiring are unchanged — this is a placement refactor; crypto/RPC behaviour is untouched.
///
/// Monochrome (state via words/weight); the per-item attention badge is the sanctioned white-on-red
/// exception. Both orientations. Not `private` so the lists and the DEBUG rigs can mount these.

// MARK: - Pending member row (inline in the Members list)

/// One pending account, rendered inline at the top of the Members subscreen: a per-item attention badge,
/// the member's REAL decrypted name (#3) with the id-stub as a secondary handle, and **Approve** /
/// **Reject**. Approve runs the existing distribute-then-admit orchestration (PROTOCOL.md §6.2); Reject
/// turns the join request down (`remove_member`). While EITHER action is in flight every pending row's
/// buttons disable (one at a time), so a double-tap can't race. `onChanged` fires after a successful
/// approve OR reject so the host can reload its member count.
struct PendingMemberApprovalRow: View {
    @ObservedObject var model: PendingMembersModel
    let member: PendingMemberRow
    var onChanged: () -> Void = {}

    var body: some View {
        let isApprovingThis = model.admitting == member.accountID
        let isRejectingThis = model.rejecting == member.accountID
        let busy = model.admitting != nil || model.rejecting != nil
        let name = model.displayName(forAccount: member.accountID)
        // ONE row: the name block on the leading edge, the actions on the trailing edge VERTICALLY CENTERED
        // against it (`.center` alignment) — matching `PendingApprovalApprovalRow` below, so the buttons sit
        // at the row's mid-height whether the name block is one line or two, rather than floating on a second
        // row of their own.
        //
        // This REPLACES a two-line layout that handed the name the full width on top, because a long name
        // used to wrap MID-WORD once two fixed-size buttons shared its line. Three guards keep that fixed now
        // that they share a line again: `Spacer(minLength: 12)` reserves a gap the name can't close;
        // `.lineLimit(1)` + `.truncationMode(.tail)` make an over-long name TRUNCATE with an ellipsis instead
        // of wrapping; and `.layoutPriority(1)` on the button pair means the buttons claim their full width
        // first, so the NAME yields the space, never the actions. At the largest accessibility type sizes the
        // name can be squeezed to little more than an ellipsis — an honest trade for keeping both actions
        // legible and tappable.
        //
        // Plain TEXT buttons — Approve in the blue action accent, Reject in destructive red. No filled pills
        // (a `.borderedProminent` Approve rendered a blank white capsule). Monochrome + the one action accent,
        // like the rest of the app.
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? "New member · \(Self.shortID(member.accountID))")
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // The subtitle needs the SAME single-line guard as the name: in a squeezed column an
                // unlimited `Text` wraps to one character per line ("A / s / k / e / d …"), which is the
                // mid-word break this layout must never produce.
                Text("Asked to join")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 12)
            if isApprovingThis || isRejectingThis {
                ProgressView()
            } else {
                HStack(spacing: 24) {
                    Button("Reject", role: .destructive) {
                        Task { await model.reject(member.accountID); if model.admitFailure == nil { onChanged() } }
                    }
                    .buttonStyle(.borderless)
                    .disabled(busy)
                    Button("Approve") {
                        Task { await model.admit(member.accountID); if model.admitFailure == nil { onChanged() } }
                    }
                    // `.plain` + `.primary`: `.borderless` inherits `CardSurfacePalette.panel` tint and
                    // renders dark-on-dark on the card plate.
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .disabled(busy)
                }
                .layoutPriority(1)
            }
        }
    }

    /// A short, honest stand-in for a member's name: the first block of the account UUID. Enough to tell
    /// two rows apart without inventing a name.
    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}

/// Read-only pending row for an invite creator who is not an admin — they can see who is waiting but
/// cannot admit (admit_member remains admin-gated server-side).
struct PendingMemberInviterRow: View {
    @ObservedObject var model: PendingMembersModel
    let member: PendingMemberRow

    var body: some View {
        let name = model.displayName(forAccount: member.accountID)
        VStack(alignment: .leading, spacing: 2) {
            Text(name ?? "New member · \(PendingMemberApprovalRow.shortID(member.accountID))")
                .font(.body)
                .foregroundStyle(.primary)
            Text("Asked to join")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Pending approval row (inline in the Recognised-people list)

/// One pending opt-in, rendered inline at the top of the Recognised-people subscreen: a per-item
/// attention badge, the person's real name (decrypted on-device, fail-closed to a neutral placeholder),
/// and **Approve** / **Reject**. Both run the existing approve/reject RPCs, unchanged. While ANY action
/// is in flight every pending row's buttons disable (one at a time). `onChanged` fires after a
/// successful approve OR reject so the host can reload its count.
struct PendingApprovalApprovalRow: View {
    @ObservedObject var model: PendingApprovalsModel
    let row: PendingApprovalRow
    var onChanged: () -> Void = {}

    var body: some View {
        let isWorkingThis = model.working == row.optinID
        // Name block on the leading edge, the Reject / Approve actions on the trailing edge VERTICALLY
        // CENTERED against it (`.center` alignment) so the buttons sit at the row's mid-height whether the
        // name block is one line or two — not pinned to the top or bottom. Plain text buttons (Approve = blue
        // action accent, Reject = destructive red); no filled pills, no mid-word wrapping (the name keeps the
        // leading width up to the buttons).
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                // The person's name is E2EE at rest; the model decrypts it on-device. Fail-closed to a
                // neutral placeholder (never "child" — a recognised person isn't always a child).
                Text(model.displayName(forOptin: row.optinID) ?? "Name not set yet").font(.body).foregroundStyle(.primary)
                Text("Asked to join").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            if isWorkingThis {
                ProgressView()
            } else {
                HStack(spacing: 24) {
                    Button("Reject", role: .destructive) {
                        Task { await model.reject(row.optinID); if model.actionFailure == nil { onChanged() } }
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.working != nil)
                    Button("Approve") {
                        Task { await model.approve(row.optinID); if model.actionFailure == nil { onChanged() } }
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.working != nil)
                }
            }
        }
    }
}

// MARK: - Standalone subscreens (DEBUG visual rigs only)

/// The admit-queue subscreen, mounted in isolation ONLY by the DEBUG `-PendingMembersRig` so the inline
/// pending-member row + Approve/Reject can be screenshotted camera-less. In the app these rows render
/// inline in the Members subscreen; this scaffold just wraps them for the rig.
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
                            PendingMemberApprovalRow(model: model, member: member, onChanged: onAdmitted)
                        }
                    }
                }
            } footer: {
                Text("Approving hands them the key so they can take part. Until then they're waiting — they can't see this Click's roster.")
                    .onFrostedBackdrop()
            }
            .cardSurface()
        }
        .task { await model.load() }
        .alert("Couldn't do that",
               isPresented: Binding(get: { model.admitFailure != nil },
                                    set: { if !$0 { model.admitFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.admitFailure ?? "")
        }
    }
}

/// The approval-queue subscreen, mounted in isolation ONLY by the DEBUG `-OptInApprovalsRig` so the
/// inline pending-approval row + Approve/Reject can be screenshotted camera-less. In the app these rows
/// render inline in the Recognised-people subscreen; this scaffold just wraps them for the rig.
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
                            PendingApprovalApprovalRow(model: model, row: row, onChanged: onChanged)
                        }
                    }
                }
            } footer: {
                Text("Approving adds this person to the Click's recognition — only members can recognise them, and the server can't read any of it.")
                    .onFrostedBackdrop()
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
}
