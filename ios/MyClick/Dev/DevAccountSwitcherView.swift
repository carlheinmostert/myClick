// MyClick/Dev/DevAccountSwitcherView.swift
#if MYCLICK_DEVELOPER
import SwiftUI

/// The DEBUG / internal-build account switcher screen (Settings -> Developer -> Accounts (dev)).
///
/// Lists the accounts held on this one phone, marks the active (live RPC principal) one, and offers
/// Switch / Add account / Remove. It exists so the two-user Clicks flow (admit / opt-in / approve)
/// can be exercised end to end on a single device: each held account has its own Secure-Enclave
/// identity key under its own Keychain tag, so a switch genuinely re-keys the principal.
///
/// Compiled out of the public App Store build along with the rest of the switcher (ADR-0004). It is
/// a plain `List`, so it lays out correctly in both orientations with no hard-coded frames.
struct DevAccountSwitcherView: View {
    @EnvironmentObject private var switcher: DevAccountSwitcher
    @EnvironmentObject private var session: AuthSessionModel

    /// The shared viewfinder model, handed in so a switch can refresh the camera roster for the
    /// now-active recognition context. Passed explicitly (not via the environment) because the
    /// viewfinder model is not an environment object.
    let viewfinder: ViewfinderModel

    var body: some View {
        List {
            Section {
                if switcher.accounts.isEmpty {
                    Text("No accounts held yet. Sign in (Settings -> Account), then Add account here to hold a second.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(switcher.accounts) { account in
                        accountRow(account)
                    }
                }
            } header: {
                Text("Held accounts")
            } footer: {
                Text("Each account here keeps its own Secure-Enclave identity key on this device, so switching genuinely changes the signed-in principal and its keys. The first account you signed in with keeps the original keys untouched.")
            }
            .cardSurface()

            Section {
                Button {
                    Task { await addAccount() }
                } label: {
                    Label("Add account", systemImage: "person.badge.plus")
                }
            } footer: {
                Text("Arms the next sign-in to be held as an additional account, then opens the sign-in flow. Sign in there as a different account; it comes back here as a new row.")
            }
            .cardSurface()

            if let error = switcher.lastError {
                Section {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                .cardSurface()
            }
        }
        .translucentCardList()
        .navigationTitle("Accounts (dev)")
        .navigationBarTitleDisplayMode(.inline)
        .task { await switcher.adoptCurrentIfNeeded(session: session, viewfinder: viewfinder) }
        // Present the sign-in screen as a sheet when Add account arms it, so the user can sign in as
        // a different account without leaving this screen. Dismissing returns here; the onOpenURL /
        // sign-in callback finishes adding the account.
        //
        // On dismissal, disarm the one-shot add-account flag. A SUCCESSFUL add has already consumed
        // (cleared) it, so this is then a no-op; an ABANDONED add (sheet closed without signing in)
        // gets cleared here, so the next ordinary sign-in is NOT silently mis-routed into the
        // add-account path.
        .sheet(isPresented: $showSignIn, onDismiss: { switcher.cancelAddAccount() }) {
            NavigationStack {
                SignInView(session: session)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showSignIn = false }
                        }
                    }
            }
        }
        // Finish an add-account whose session landed INSIDE the sign-in sheet (i.e. without
        // routing through `MyClickApp.onOpenURL`).
        //
        // The magic-link path normally finishes in `onOpenURL` (it consumes the same one-shot
        // pending flag when the OS reopens the app on the callback URL). This `onChange` is the
        // belt-and-braces seam for any sign-in that publishes a new `session.accountID` without an
        // onOpenURL callback (a passkey add-account in a future slice, or a callback that lands
        // while the sheet is up). The flag is one-shot and consumed atomically, so exactly ONE of
        // the two seams ever runs the add — the other sees `false` and no-ops.
        .onChange(of: session.accountID) { _, newID in
            guard newID != nil, switcher.consumePendingAddAccount() else { return }
            Task {
                await switcher.finishAddingAccount(session: session, viewfinder: viewfinder)
                showSignIn = false
            }
        }
    }

    /// Drives the Add-account sign-in sheet.
    @State private var showSignIn = false

    @ViewBuilder
    private func accountRow(_ account: DevAccountSwitcher.StoredAccount) -> some View {
        let isActive = switcher.activeID == account.id
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(account.label)
                    .font(.body)
                Text(account.id.uuidString)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isActive {
                // Recovery affordance (BUG 1): republish THIS device's identity key for the active
                // account and re-distribute the Clicks it admins, healing wraps orphaned by an earlier
                // wrong-key publish. Reports (via lastError) what the admin / a re-create must finish.
                Button("Repair keys") {
                    Task { await switcher.repairActiveAccountKeys() }
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Republish this device's identity key and re-distribute the Clicks you admin")
                Label("Active", systemImage: "checkmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Active account")
            } else {
                Button("Switch") {
                    Task { await switcher.switchTo(account, session: session, viewfinder: viewfinder) }
                }
                .buttonStyle(.bordered)
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                Task { await switcher.removeAccount(account, session: session, viewfinder: viewfinder) }
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }

    /// Arm the add-account path, then open the sign-in sheet. The actual hold + key-mint happens in
    /// the gated onOpenURL / sign-in callback once the new account's session lands.
    private func addAccount() async {
        switcher.beginAddAccount()
        showSignIn = true
    }
}
#endif
