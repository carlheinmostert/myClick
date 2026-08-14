import SwiftUI

/// A20 — accept an Organisation invitation from a deep link / universal link.
///
/// Peek names the Organisation (plaintext, outside the encryption boundary).
/// Accept binds membership and activates any seat held for the invitation.
/// Auth-gated: signed-out invitees see Sign in; after provisioning, Accept runs.
struct OrganisationInviteView: View {
    @StateObject var model: OrganisationInviteViewModel
    @EnvironmentObject private var session: AuthSessionModel
    @Environment(\.dismiss) private var dismiss
    @State private var showSignIn = false
    @State private var contentHeight: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Organisation invitation")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)

            switch model.phase {
            case .loading:
                ProgressView("Looking up the invitation…")
            case .needsSignIn:
                Text("Sign in with the invited address to accept.")
                    .foregroundStyle(.secondary)
                Button("Sign in") { showSignIn = true }
                    .buttonStyle(.borderedProminent)
            case .ready(let name, let role):
                Text("\(name) invited you to join them on myClick.")
                    .foregroundStyle(.primary)
                Text("You would join as \(roleLabel(role)). A licence held for you becomes active when you accept.")
                    .foregroundStyle(.secondary)
                Button("Accept invitation") {
                    Task { await model.accept() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.accepting)
            case .accepted(let name):
                Text("You're in \(name).")
                    .foregroundStyle(.primary)
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
            case .unavailable:
                Text("This invitation is not available. It may have expired, been cancelled, or already been used.")
                    .foregroundStyle(.secondary)
            case .failed(let message):
                Text(message)
                    .foregroundStyle(.secondary)
                Button("Try again") {
                    Task { await model.load() }
                }
                .buttonStyle(.borderedProminent)
            }

            Button("Close") { dismiss() }
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { proxy in
                Color.white.onAppear { contentHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { _, new in contentHeight = new }
            }
        )
        .environment(\.colorScheme, .light)
        .presentationBackground(Color.white)
        .presentationDetents([.height(contentHeight)])
        .presentationDragIndicator(.hidden)
        .task { await model.load() }
        .onChange(of: session.accountID) { _, id in
            if id != nil { Task { await model.load() } }
        }
        .sheet(isPresented: $showSignIn) {
            NavigationStack {
                SignInView(session: session)
            }
        }
    }

    private func roleLabel(_ role: String) -> String {
        switch role {
        case "admin": return "a Seat Admin"
        case "member": return "a Member"
        default: return role
        }
    }
}

@MainActor
final class OrganisationInviteViewModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case needsSignIn
        case ready(organisationName: String, role: String)
        case accepted(organisationName: String)
        case unavailable
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var accepting = false

    private let token: String
    private let isSignedIn: () -> Bool
    private let api: OrganisationInviteApi
    private var peekedName: String?

    init(token: String, isSignedIn: @escaping () -> Bool, api: OrganisationInviteApi = Backend.api) {
        self.token = token
        self.isSignedIn = isSignedIn
        self.api = api
    }

    func load() async {
        phase = .loading
        guard isSignedIn() else {
            phase = .needsSignIn
            return
        }
        do {
            guard let peek = try await api.peekOrganisationInvitation(token: token) else {
                phase = .unavailable
                return
            }
            peekedName = peek.organisationName
            phase = .ready(organisationName: peek.organisationName, role: peek.offeredRole)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func accept() async {
        accepting = true
        defer { accepting = false }
        do {
            _ = try await api.acceptOrganisationInvitation(token: token)
            phase = .accepted(organisationName: peekedName ?? "the Organisation")
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

protocol OrganisationInviteApi {
    func peekOrganisationInvitation(token: String) async throws -> OrganisationInvitationPeek?
    func acceptOrganisationInvitation(token: String) async throws -> UUID
}

extension ApiClient: OrganisationInviteApi {}
