// MyClick/Settings/PasskeyManagementView.swift
import SwiftUI

/// The passkey-management screen (ADR-0017, passkey design spec §5.5).
///
/// Lists the signed-in account's registered passkeys (label + last-used), with two ways to
/// remove one — an explicit **Delete** button AND swipe-to-delete (the house rule keeps BOTH;
/// row taps can starve a swipe, so the button is the reliable path). "Add a passkey" reuses the
/// existing `PasskeyService.registerPasskey` flow.
///
/// **Guardrail (spec §5.5):** before removing the LAST passkey we show a confirm warning — that
/// leaves email magic-link as the only way to sign in. The warning is honest, not alarmist.
///
/// Reached signed-in only (from Settings → Account → Passkeys). Fails loud: a list-load or a
/// delete failure surfaces in a calm, public-facing line (curated via `AuthDiagnostics`), never
/// swallowed.
struct PasskeyManagementView: View {
    /// The shared auth session — its `email` names a newly-added passkey (the WebAuthn userName),
    /// exactly as the signed-in "Set up a passkey" action does in `SignInView`.
    @ObservedObject var session: AuthSessionModel

    /// The passkeys currently shown. Loaded on appear and after add/delete.
    @State private var passkeys: [PasskeyService.PasskeyInfo] = []

    /// First load in flight (distinct from a row-level action) so we can show a spinner.
    @State private var isLoading = false

    /// An add / delete is in flight — disables the controls so a double-tap can't fire twice.
    @State private var isWorking = false

    /// The passkey the user asked to delete that would empty the account — held while the
    /// last-passkey confirmation dialog is up. nil when no such confirmation is pending.
    @State private var pendingLastDelete: PasskeyService.PasskeyInfo?

    /// The outcome / error line under the list. Curated, public-facing.
    @State private var status: StatusLine?

    private struct StatusLine: Equatable {
        var text: String
        var isError: Bool
    }

    var body: some View {
        Form {
            // X45 — LAST-PASSKEY guardrail confirms INLINE (no modal popup): the Delete button / swipe on
            // the only remaining passkey is the ARM; this in-place banner is the deliberate second confirm.
            if let passkey = pendingLastDelete {
                Section {
                    InlineConfirmBanner(
                        message: "This leaves email magic-link as your only way to sign in.",
                        confirmTitle: "Remove passkey",
                        confirmSystemImage: "trash",
                        cancelTitle: "Keep it",
                        accessibilityID: "remove-last-passkey",
                        onConfirm: {
                            pendingLastDelete = nil
                            Task { await delete(passkey) }
                        },
                        onCancel: { pendingLastDelete = nil })
                }
                .cardSurface()
            }

            Section {
                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Loading…").foregroundStyle(.secondary)
                    }
                } else if passkeys.isEmpty {
                    Text("No passkeys yet. Add one so you can sign in with just your face or device passcode.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(passkeys) { passkey in
                        passkeyRow(passkey)
                            // Swipe-to-delete kept ALONGSIDE the in-row Delete button (house rule).
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    requestDelete(passkey)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .disabled(isWorking)
                            }
                    }
                }
            } header: {
                Text("Your passkeys")
            } footer: {
                if let status {
                    Text(status.text)
                        .foregroundStyle(status.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                } else {
                    Text("A passkey signs you in with your face or device passcode — no password, nothing to phish. Add one per device you use.")
                }
            }
            .cardSurface()

            Section {
                Button {
                    Task { await addPasskey() }
                } label: {
                    HStack {
                        if isWorking { ProgressView().padding(.trailing, 4) }
                        Text("Add a passkey")
                    }
                    .frame(maxWidth: .infinity)
                }
                // The screen's ONE primary action, so it gets the full-width house prominent style. NOT a
                // bare Button: `translucentCardList()` pins the List's `.tint` to `CardSurfacePalette.panel`
                // so the nav bar reads panel-grey, and a tint-following style renders this label in that same
                // near-black on the near-black card plate — invisible. `StableProminentButtonStyle` ignores
                // the tint entirely (opaque blue fill, hard-coded white label), so it stays legible on any
                // camera backdrop. Its static fill also avoids the per-frame flicker of `.borderedProminent`.
                .buttonStyle(StableProminentButtonStyle())
                .disabled(isWorking)
            }
            .cardSurface()
        }
        .translucentCardList()
        .navigationTitle("Passkeys")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        // X45 — the last-passkey guardrail (spec §5.5) confirms INLINE now (the arm-then-confirm banner at
        // the top of the list), so there is no modal confirmation dialog here.
    }

    // MARK: - rows

    @ViewBuilder private func passkeyRow(_ passkey: PasskeyService.PasskeyInfo) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(passkey.label?.isEmpty == false ? passkey.label! : "Passkey")
                .font(.body)
            Text(lastUsedLine(passkey))
                .font(.footnote)
                .foregroundStyle(.secondary)

            // Explicit Delete button kept alongside the swipe (house rule). It's the reliable
            // path; the swipe is the secondary affordance.
            Button(role: .destructive) {
                requestDelete(passkey)
            } label: {
                Text("Delete")
                    .font(.footnote)
            }
            .buttonStyle(.borderless)
            .disabled(isWorking)
            .padding(.top, 2)
        }
        .padding(.vertical, 2)
    }

    /// "Last used 12 Jun 2026" / "Never used yet" / "Added 12 Jun 2026" — plain English.
    private func lastUsedLine(_ passkey: PasskeyService.PasskeyInfo) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        if let used = passkey.lastUsedAt {
            return "Last used \(formatter.string(from: used))"
        }
        if let added = passkey.createdAt {
            return "Added \(formatter.string(from: added)) — not used yet"
        }
        return "Not used yet"
    }

    // MARK: - actions

    /// Route a delete request. If this is the LAST passkey, raise the confirm dialog first;
    /// otherwise delete straight away.
    private func requestDelete(_ passkey: PasskeyService.PasskeyInfo) {
        if passkeys.count <= 1 {
            pendingLastDelete = passkey
        } else {
            Task { await delete(passkey) }
        }
    }

    private func load() async {
        isLoading = true
        status = nil
        defer { isLoading = false }
        do {
            passkeys = try await Backend.passkey.listPasskeys()
        } catch {
            status = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .registerPasskey),
                isError: true)
        }
    }

    private func addPasskey() async {
        let email = session.email ?? ""
        guard !email.isEmpty else {
            status = StatusLine(text: "No email on this account to name the passkey.", isError: true)
            return
        }
        isWorking = true
        status = nil
        defer { isWorking = false }
        do {
            try await Backend.passkey.registerPasskey(email: email)
            passkeys = try await Backend.passkey.listPasskeys()
            status = StatusLine(text: "Passkey added.", isError: false)
        } catch {
            status = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .registerPasskey),
                isError: true)
        }
    }

    private func delete(_ passkey: PasskeyService.PasskeyInfo) async {
        isWorking = true
        status = nil
        defer { isWorking = false }
        do {
            _ = try await Backend.passkey.deletePasskey(credentialId: passkey.credentialID)
            passkeys = try await Backend.passkey.listPasskeys()
        } catch {
            status = StatusLine(
                text: AuthDiagnostics.userFacingMessage(for: error, context: .registerPasskey),
                isError: true)
        }
    }
}
