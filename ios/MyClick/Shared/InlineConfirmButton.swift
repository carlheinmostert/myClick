import SwiftUI

/// THE INLINE ARM-CONFIRM DESTRUCTIVE CONTROLS — the app-wide way a destructive action confirms IN PLACE
/// instead of throwing a modal popup (Carl's X45 rule: NO modal confirmation popups anywhere). These are the
/// list-row / inline siblings of the tool-card `ActionTile` ring (X54): the SAME two-tap arm-then-confirm
/// safety, rendered as a row rather than a pill tile, so a `.confirmationDialog` / destructive `.alert` never
/// steals the screen.
///
/// Two shapes, one language:
///   * `InlineConfirmButton` — a destructive button that ARMS ITSELF on the first tap. Use it wherever a
///     `Button(role: .destructive) { flag = true }` + `.confirmationDialog(...)` pair used to live (Leave /
///     Archive a Click, Remove a look, Remove a person, Revoke an invite, Delete a place). First tap arms
///     (light haptic, the row morphs to "Tap again to <verb>", the honest consequence copy appears beneath,
///     a hairline bar races a ~3s countdown); a second tap FIRES (firm haptic); the window expiring
///     auto-DISARMS. The action never runs on its own — only the confirm tap fires it.
///   * `InlineConfirmBanner` — the armed-confirm on its own, for when the ARM is a DIFFERENT gesture (a
///     Toggle flipped off, a swipe-to-delete on the last place). The gesture reveals the banner; the banner
///     is the second, deliberate confirm. Same copy + countdown + auto-cancel, plus an explicit "Cancel".
///
/// The arm window is the shared house constant `ActionGate.armWindowSeconds`, so these rows and the tool-card
/// tile agree on how long "armed" lasts. Reduce-motion pins the countdown bar static (the morph + copy carry
/// the "armed" signal without the sweep). The destructive tint is the SYSTEM `.destructive` button role
/// (Apple's standard destructive affordance) — not a bespoke app colour, so the monochrome-UI rule (which
/// governs colour used to ENCODE state) is untouched.
///
/// **The red is a claim, so it is optional.** `InlineConfirmButton.isDestructive` defaults to `true` and every
/// pre-existing site keeps it: those really do destroy something (leave, archive, remove, delete). A
/// consequential act that destroys NOTHING passes `false` and gets the same two-tap gate in the ordinary
/// tint — because colour here has to carry a FUNCTIONAL signal, and painting a non-deletion red tells the
/// user we deleted their data. The first such site is the streaming withdrawal on the per-dependent Click
/// page, which stops onward delivery of photos the relay keeps holding, intact, until they expire.
struct InlineConfirmButton: View {
    /// The idle button's title — the destructive verb phrase ("Leave this Click", "Remove this look").
    let title: String
    /// An optional leading SF Symbol for the idle button ("trash", "person.crop.circle.badge.minus"), or nil
    /// for a text-only row (matches the sites that used a bare `Button("Leave this Click", …)`).
    var systemImage: String?
    /// The short confirm verb, lower-cased into "Tap again to <verb>" ("leave", "archive", "remove"). Keep it
    /// SHORT — the honest detail belongs in `message`.
    let confirmVerb: String
    /// The honest consequence copy shown WHILE ARMED (the old dialog's `message`). nil shows no detail line.
    var message: String?
    /// Whether the row carries the SYSTEM `.destructive` role (red). `true` (the default) is every site that
    /// really destroys something, so those are unchanged. Pass `false` for an act that is consequential
    /// enough to deserve the two-tap gate but destroys nothing — the gate, the copy slot, the countdown and
    /// the haptics are identical, only the claim the colour makes goes away.
    var isDestructive: Bool = true
    /// COMPACT form for a tight space (a sheet column): the button morphs its own label in place ("Tap
    /// again") with no message row and no countdown bar, so it adds no height. The two-tap safety is
    /// unchanged.
    var compact: Bool = false
    /// An accessibility-identifier root so tests / the device rig can find the idle button (`<id>`) and,
    /// while armed, the same button reads its confirm label.
    var accessibilityID: String?
    /// Run the destructive action — called ONLY on the confirm tap, never on arm or timeout.
    let action: () -> Void

    init(title: String,
         systemImage: String? = nil,
         confirmVerb: String,
         message: String? = nil,
         compact: Bool = false,
         isDestructive: Bool = true,
         accessibilityID: String? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.confirmVerb = confirmVerb
        self.message = message
        self.compact = compact
        self.isDestructive = isDestructive
        self.accessibilityID = accessibilityID
        self.action = action
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The arm identity — non-nil WHILE ARMED (a fresh id per arm, so re-arming restarts the auto-disarm
    /// clock and the countdown). nil = idle. One piece of truth for the whole gate.
    @State private var armID: UUID? = nil
    @State private var countdown: CGFloat = 1

    private var isArmed: Bool { armID != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: (isArmed && !compact) ? 10 : 0) {
            // `role: nil` is the ordinary (non-red) button. A nil role is the SAME control minus the
            // destructive claim — not a bespoke style — so the two shapes stay one component.
            Button(role: isDestructive ? .destructive : nil) { handleTap() } label: { labelView }
                .buttonStyle(.borderless)
                .modifier(OptionalAID(id: accessibilityID))

            if isArmed && !compact {
                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                InlineConfirmCountdownBar(fraction: countdown)
            }
        }
        // The auto-disarm clock, keyed on the arm identity: each arm (re)starts a fresh window and a
        // fire / re-arm (armID changing) cancels the pending disarm. It NEVER fires the action — only
        // returns the row to idle, so the button that leaves the hierarchy can't strand it armed.
        .task(id: armID) {
            guard armID != nil else { return }
            countdown = 1
            await Task.yield()   // let `countdown = 1` commit before the animated sweep to 0
            if !reduceMotion {
                withAnimation(.linear(duration: ActionGate.armWindowSeconds)) { countdown = 0 }
            }
            try? await Task.sleep(nanoseconds: UInt64(ActionGate.armWindowSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { armID = nil }
        }
    }

    @ViewBuilder private var labelView: some View {
        Group {
            if isArmed {
                Label(compact ? "Tap again" : "Tap again to \(confirmVerb.lowercased())",
                      systemImage: "exclamationmark.triangle.fill")
            } else if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
        .font((compact ? Font.footnote : Font.body).weight(isArmed ? .semibold : .regular))
        .frame(maxWidth: labelMaxWidth, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Full-width tap target for a list row; intrinsic width for the compact (sheet-column) form.
    private var labelMaxWidth: CGFloat? { compact ? nil : .infinity }

    private func handleTap() {
        // Shared transition law with the tool-card tile: a tap on an idle control ARMS, a tap on the
        // already-armed control FIRES. (Enabled is governed by any `.disabled(…)` the caller applies — a
        // disabled SwiftUI Button never delivers its tap, so `handleTap` isn't reached.)
        switch ActionGate.tap(isArmed: isArmed, isEnabled: true) {
        case .ignore:
            break
        case .arm:
            Haptics.tap()
            withAnimation(.easeInOut(duration: 0.2)) { armID = UUID() }
        case .fire:
            Haptics.cutTear()
            armID = nil
            action()
        }
    }
}

/// The armed-confirm on its OWN — for a destructive action whose ARM is a separate gesture (a Toggle flipped
/// off, a swipe-to-delete). The gesture reveals this banner in place (no popup); the banner is the second,
/// deliberate confirm. It owns its own ~3s countdown and AUTO-CANCELS (calls `onCancel`) when the window
/// closes, matching the tool-card tile's auto-disarm. A firm haptic fires on confirm.
struct InlineConfirmBanner: View {
    /// The honest consequence copy (the old dialog's `message`), or nil for none.
    var message: String?
    /// The destructive confirm button's title — the second, deliberate tap ("Stop recognising Ada",
    /// "Remove the last place").
    let confirmTitle: String
    /// The confirm button's leading glyph.
    var confirmSystemImage: String = "exclamationmark.triangle.fill"
    /// Whether to show the explicit "Cancel" (the old dialog's cancel). Default true.
    var showsCancel: Bool = true
    /// The cancel button's title ("Cancel", "Keep it", "Keep recognising").
    var cancelTitle: String = "Cancel"
    /// An accessibility-identifier root (`<id>-confirm`, `<id>-cancel`).
    var accessibilityID: String?
    /// Run the destructive action (the confirm tap).
    let onConfirm: () -> Void
    /// Back out without acting — from the Cancel tap OR the window expiring.
    let onCancel: () -> Void

    init(message: String? = nil,
         confirmTitle: String,
         confirmSystemImage: String = "exclamationmark.triangle.fill",
         showsCancel: Bool = true,
         cancelTitle: String = "Cancel",
         accessibilityID: String? = nil,
         onConfirm: @escaping () -> Void,
         onCancel: @escaping () -> Void) {
        self.message = message
        self.confirmTitle = confirmTitle
        self.confirmSystemImage = confirmSystemImage
        self.showsCancel = showsCancel
        self.cancelTitle = cancelTitle
        self.accessibilityID = accessibilityID
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var countdown: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(role: .destructive) {
                Haptics.cutTear()
                onConfirm()
            } label: {
                Label(confirmTitle, systemImage: confirmSystemImage)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .modifier(OptionalAID(id: accessibilityID.map { "\($0)-confirm" }))

            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            InlineConfirmCountdownBar(fraction: countdown)

            if showsCancel {
                Button { onCancel() } label: {
                    Text(cancelTitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .modifier(OptionalAID(id: accessibilityID.map { "\($0)-cancel" }))
            }
        }
        .padding(.vertical, 2)
        // Owns its window: race the bar on appear and auto-cancel when it closes. Cancelled the moment the
        // banner leaves the hierarchy (confirm / cancel removed it), so the timeout can't double-fire.
        .task {
            countdown = 1
            await Task.yield()
            if !reduceMotion {
                withAnimation(.linear(duration: ActionGate.armWindowSeconds)) { countdown = 0 }
            }
            try? await Task.sleep(nanoseconds: UInt64(ActionGate.armWindowSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            onCancel()
        }
    }
}

/// The hairline countdown bar shared by both inline-confirm shapes: a full-width track with a leading fill
/// that shrinks 1 -> 0 over the arm window. Cosmetic — the `.task` clocks own the actual disarm — so a
/// dropped animation frame never leaves a control stuck armed. Monochrome (secondary), never a hue.
private struct InlineConfirmCountdownBar: View {
    let fraction: CGFloat

    var body: some View {
        Capsule()
            .fill(.secondary.opacity(0.2))
            .frame(maxWidth: .infinity)
            .frame(height: 3)
            .overlay(
                Capsule()
                    .fill(.secondary)
                    .scaleEffect(x: max(0, min(1, fraction)), y: 1, anchor: .leading)
            )
            .accessibilityHidden(true)
    }
}

/// Applies `.accessibilityIdentifier(_:)` only when an id was provided, so a site with no identifier stays
/// exactly as it was.
private struct OptionalAID: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id { content.accessibilityIdentifier(id) } else { content }
    }
}
