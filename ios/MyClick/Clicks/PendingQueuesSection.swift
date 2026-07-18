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
/// It also owns `PendingApprovalRowLayout`, the shared fit-driven shape those two rows AND
/// `ClickMembersSection`'s photographer-request row all wear, so the name-plus-two-actions layout is
/// defined once rather than three times.
///
/// Monochrome (state via words/weight); the per-item attention badge is the sanctioned white-on-red
/// exception. Both orientations. Not `private` so the lists and the DEBUG rigs can mount these.

// MARK: - Shared pending-approval row shape

/// The layout EVERY pending-approval row wears — the admit queue, the opt-in approval queue, and the
/// photographer-request queue in `ClickMembersSection`. All three are the same thing structurally: a name
/// block on the leading edge and a turn-down / approve pair of actions, so the shape lives here once
/// instead of three times.
///
/// **The layout is chosen by fit, not by a Dynamic Type threshold.** `ViewThatFits` walks three
/// candidates in order and takes the first whose ideal width fits the row:
///
///   1. **One row** — name leading, actions trailing, VERTICALLY CENTERED against it. This is the shape
///      the product wants and the one that renders at every normal text size.
///   2. **Two rows** — name across the full width, the action pair right-aligned beneath it. Taken once
///      the name and both buttons can no longer share a line.
///   3. **Two rows, actions stacked** — as above but one action per line. Taken at the largest
///      accessibility sizes, where even a lone `HStack` of two buttons overflows and the labels
///      themselves hyphen-break ("Re-/ject") and overlap.
///
/// Why the fallbacks exist: on ONE row the buttons take their width first (`.layoutPriority(1)`), so the
/// name yields. Past a point the name has nothing left to yield and collapses to a bare ellipsis — three
/// pending rows then read identically and an admin cannot tell WHO they are approving. That is a
/// functional failure, not a cosmetic one, which is why the row re-flows instead of shrinking further.
///
/// `minimumNameWidth` is what makes the hand-off automatic. Each candidate declares it as the name
/// block's IDEAL width, so `ViewThatFits` asks "do the actions plus a readable name fit?" rather than
/// "does the whole untruncated name fit?" — without it a long name would never fit on one line and
/// candidate 1 could never win, even at the default text size. It is `@ScaledMetric`, so the bar rises
/// with the text size exactly as the buttons do; there is no hardcoded size-category comparison anywhere.
///
/// Guards that survive in every candidate: `.lineLimit(1)` + `.truncationMode(.tail)` on BOTH the name
/// and its subtitle (an unlimited `Text` in a squeezed column wraps to one character per line —
/// "A / s / k / e / d" — which is the mid-word break this layout must never produce), and
/// `Spacer(minLength: 12)` on the one-row candidate so the name can never close the gap to the buttons.
///
/// The caller supplies its own two buttons so each queue keeps its own copy and roles, but all three wear
/// the SAME treatment: **Approve** is `.plain` + `.primary`, and the **turn-down** is `.borderless` +
/// `role: .destructive`. Both halves of that matter on the card plate — `translucentCardList()` pins
/// `.tint` to `CardSurfacePalette.panel`, the exact grey `CardPlate` fills with, so a `.borderless` button
/// with no role renders dark-on-dark and all but disappears; a destructive role overrides that tint with
/// the sanctioned red, which is why only the turn-down can afford `.borderless`.
struct PendingApprovalRowLayout<TurnDown: View, Approve: View>: View {
    /// The person's name, already decrypted / failed-closed to a placeholder by the caller.
    let title: String
    /// The one-line explanation beneath it ("Asked to join", "Wants to take photos here").
    let subtitle: String
    /// True while THIS row's decision is in flight — both actions are replaced by a spinner.
    let isBusy: Bool
    @ViewBuilder var turnDown: () -> TurnDown
    @ViewBuilder var approve: () -> Approve

    /// The narrowest name column worth keeping on one row, scaled with the text size. Below this the row
    /// re-flows rather than truncate the name into uselessness. Tuned so the one-row shape survives the
    /// whole normal text range (through xxxLarge) and hands off at the first accessibility size.
    @ScaledMetric(relativeTo: .body) private var minimumNameWidth: CGFloat = 72

    var body: some View {
        ViewThatFits(in: .horizontal) {
            actionsBesideName
            actionsBeneathName
            actionsStackedBeneathName
        }
    }

    /// Name + subtitle, both hard-limited to one line. `idealWidth` is the measurement hook `ViewThatFits`
    /// reads; it does not constrain the real layout, which still gets whatever width the row can spare.
    private var nameBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(idealWidth: minimumNameWidth, alignment: .leading)
    }

    /// Candidate 1 — what the product asked for: actions on the SAME row as the name, at its mid-height.
    private var actionsBesideName: some View {
        HStack(alignment: .center, spacing: 12) {
            nameBlock
            Spacer(minLength: 12)
            actionPair
                .layoutPriority(1)
        }
    }

    /// Candidate 2 — the name reclaims the full width; the pair drops to its own right-aligned line.
    private var actionsBeneathName: some View {
        VStack(alignment: .leading, spacing: 8) {
            nameBlock
                .frame(maxWidth: .infinity, alignment: .leading)
            actionPair
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// Candidate 3 — the accessibility floor: one action per line, so a label can never hyphen-break.
    private var actionsStackedBeneathName: some View {
        VStack(alignment: .leading, spacing: 8) {
            nameBlock
                .frame(maxWidth: .infinity, alignment: .leading)
            actionColumn
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder private var actionPair: some View {
        if isBusy {
            ProgressView()
        } else {
            HStack(spacing: 24) {
                turnDown()
                approve()
            }
        }
    }

    @ViewBuilder private var actionColumn: some View {
        if isBusy {
            ProgressView()
        } else {
            VStack(alignment: .trailing, spacing: 12) {
                turnDown()
                approve()
            }
        }
    }
}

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
        // The shared fit-driven shape (`PendingApprovalRowLayout`): actions sit on the SAME row as the name
        // and vertically centred against it, dropping to their own line — and finally to one per line — only
        // where the name would otherwise collapse to a bare ellipsis or the labels would hyphen-break. The
        // name/subtitle single-line guards and the buttons-take-width-first rule live in the layout.
        //
        // Plain TEXT buttons — Approve in the ordinary white row text, Reject in destructive red. No filled
        // pills (a `.borderedProminent` Approve rendered a blank white capsule). Monochrome like the rest of
        // the app; the red turn-down is the sanctioned destructive exception, and Approve takes no colour of
        // its own — it reads as an ordinary action.
        PendingApprovalRowLayout(
            title: name ?? "New member · \(Self.shortID(member.accountID))",
            subtitle: "Asked to join",
            isBusy: isApprovingThis || isRejectingThis
        ) {
            Button("Reject", role: .destructive) {
                Task { await model.reject(member.accountID); if model.admitFailure == nil { onChanged() } }
            }
            .buttonStyle(.borderless)
            .disabled(busy)
        } approve: {
            Button("Approve") {
                Task { await model.admit(member.accountID); if model.admitFailure == nil { onChanged() } }
            }
            // `.plain` + `.primary`: `.borderless` inherits `CardSurfacePalette.panel` tint and
            // renders dark-on-dark on the card plate.
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .disabled(busy)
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
        // The shared fit-driven shape (`PendingApprovalRowLayout`) — the same one the admit and
        // photographer-request queues wear. This row previously carried the one-row shape WITHOUT its
        // guards: no `lineLimit`, no `layoutPriority`, so at accessibility text sizes the name and subtitle
        // wrapped one character per line. Adopting the shared layout is what closes that.
        //
        // Plain text buttons (Approve = the ordinary white row text, Reject = destructive red); no filled
        // pills. Approve was `.borderless` here — the only one of the three queues that was — so it took
        // the card plate's own grey as its tint and read as a barely-visible label beside a bright red
        // Reject. It now wears the same `.plain` + `.primary` as the other two.
        PendingApprovalRowLayout(
            // The person's name is E2EE at rest; the model decrypts it on-device. Fail-closed to a
            // neutral placeholder (never "child" — a recognised person isn't always a child).
            title: model.displayName(forOptin: row.optinID) ?? "Name not set yet",
            subtitle: "Asked to join",
            isBusy: isWorkingThis
        ) {
            Button("Reject", role: .destructive) {
                Task { await model.reject(row.optinID); if model.actionFailure == nil { onChanged() } }
            }
            .buttonStyle(.borderless)
            .disabled(model.working != nil)
        } approve: {
            Button("Approve") {
                Task { await model.approve(row.optinID); if model.actionFailure == nil { onChanged() } }
            }
            // `.plain` + `.primary`: `.borderless` inherits `CardSurfacePalette.panel` tint and
            // renders dark-on-dark on the card plate.
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .disabled(model.working != nil)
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
