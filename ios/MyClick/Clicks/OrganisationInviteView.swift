import SwiftUI

/// A20 — accept an Organisation invitation from a deep link / universal link.
///
/// Peek names the Organisation (plaintext, outside the encryption boundary).
/// Accept binds membership and activates any seat held for the invitation.
/// Auth-gated: signed-out invitees see Sign in; after provisioning, Accept runs.
///
/// ## Why the card measures itself, and why the measurement needs `.fixedSize`
///
/// SwiftUI has no "as tall as its content" detent, so the single `.height(...)` detent is driven by a
/// height a `GeometryReader` in `.background` measures and feeds back. That loop CONVERGES DOWNWARD
/// ONLY, and this sheet shipped caught in it. Seeded at 240 it presented at 240; SwiftUI compressed
/// both body `Text` views to one truncated line each to fit the height it had been given; the
/// GeometryReader then measured that COMPRESSED height — so 240 confirmed itself and the copy stayed
/// ellipsised on every launch. The loop looked fine for shorter content only because shrinking is the
/// one direction it can travel.
///
/// PROVED ON THE SIMULATOR BEFORE IT WAS FIXED (2026-08-15, `OrganisationInviteRig`): re-seeding at 600
/// with the copy and every other line unchanged rendered both paragraphs in full. The copy was never too
/// long; the detent never grew.
///
/// `.fixedSize(horizontal: false, vertical: true)` on the card body is the fix, and it is applied to the
/// CONTAINER rather than to each `Text`. A proposed height of nil reaches the whole subtree, so every
/// line of copy — including the next one somebody adds — reports its true multi-line height and the
/// detent grows to meet it. Per-`Text` modifiers would fix today's two strings and silently fail on the
/// third. iOS 18's `.presentationSizing(.fitted)` would replace the whole mechanism with one modifier;
/// `ios/project.yml` pins iOS 17.0, so it is not available yet. When the floor rises, delete the
/// GeometryReader, the `@State`, and this note together.
struct OrganisationInviteView: View {
    @StateObject var model: OrganisationInviteViewModel
    @EnvironmentObject private var session: AuthSessionModel
    @Environment(\.dismiss) private var dismiss
    @State private var showSignIn = false
    @State private var contentHeight: CGFloat = 240

    /// Called when the user takes A39's offer to sign out and come back on the invited address, carrying
    /// the Organisation name this card PEEKED — the app root holds a token and nothing else, and the
    /// gate needs the name to say what the user is finishing. The app root's closure parks both in the
    /// one-shot handover slot and raises the gate; nil (the rig, and any future host with no gate)
    /// simply hides the offer, so the card can never present an action that would dead-end.
    var onSwitchAccount: ((String?) -> Void)?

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
                actions(primary: ("Sign in", { showSignIn = true }))
            case .ready(let name, let role):
                Text("\(name) invited you to join them on myClick.")
                    .foregroundStyle(.primary)
                // A28 DELETED THE HEDGE THIS LINE USED TO CARRY. It read "A licence held for you becomes
                // active when you accept" — the vaguer promise the invitation email stopped making when
                // it started naming the licence the Organisation reserved and saying who is paying. A
                // reader arrives here straight off that mail, so the old sentence was contradicting the
                // message that sent them.
                //
                // The replacement is the sentence web/org-invite/index.html already ships, lifted whole
                // rather than written again, so the page and the sheet cannot drift. It NAMES NO PRODUCT
                // AND NO PRICE, for the reasons set out at web/org-invite/index.html:62-77: not the
                // price, because the reader is not paying and a number invites exactly the worry the
                // sentence exists to remove; not the product, because this surface reads the invitation
                // through peek_organisation_invitation, which is anon-executable by design and would have
                // to be dropped and recreated to return one. The email named the licence; this confirms
                // who is paying for it, which is the half a reader arrives here doubting.
                Text("You would join as \(roleLabel(role)). If your invitation email named a licence, the Organisation that invited you is paying for it — nothing is billed to you, and it starts working the moment you accept.")
                    .foregroundStyle(.secondary)
                actions(primary: ("Accept invitation",
                                  { Task { await model.accept() } }),
                        primaryDisabled: model.accepting)
            case .accepted(let name):
                Text("You're in \(name).")
                    .foregroundStyle(.primary)
                // The one state with a terminal action of its own, so Done stands alone rather than
                // beside a Close that would mean the identical thing.
                actions(primary: ("Done", { dismiss() }), showsClose: false)
            case .wrongAccount(let name):
                wrongAccount(organisationName: name)
            case .unavailable:
                Text("This invitation is not available. It may have expired, been cancelled, or already been used.")
                    .foregroundStyle(.secondary)
                actions()
            case .failed(let message):
                Text(message)
                    .foregroundStyle(.secondary)
                actions(primary: ("Try again", { Task { await model.load() } }))
            }
        }
        // See the note on the type: applied to the CONTAINER so the whole subtree is measured at its
        // true height, not to the individual `Text` views, which would fix only today's strings.
        .fixedSize(horizontal: false, vertical: true)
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

    // MARK: - A39, the wrong account

    /// The refusal the server hands back when an ADDRESSED invitation is presented by an account that is
    /// not the addressee — including an account that is already a member, or an admin, of the very
    /// Organisation doing the inviting. Being a member does not change the answer.
    ///
    /// IT NAMES THE CALLER'S OWN ADDRESS AND NEVER THE ADDRESSEE'S, which is the same rule the RPC's
    /// refusal follows and for the same reason: echoing the addressee would tell any link-holder which
    /// address was invited, and forwarding-resistance is the whole thing an addressed invitation buys.
    /// The real recipient already knows which address it went to, so naming it here would tell only the
    /// wrong person something new. It may name the ORGANISATION, because the peek does that for anybody
    /// holding the link already.
    ///
    /// THE OFFER IS AN OFFER. Signing out costs this user a re-authentication, and the account they are
    /// on may be the one they actually wanted; nothing here happens on its own. Taking it runs the
    /// ordinary passkey flow, so control of the invited address is still PROVEN rather than asserted.
    @ViewBuilder
    private func wrongAccount(organisationName: String?) -> some View {
        Text(organisationName.map { "This invitation to \($0) was sent to a different address." }
                ?? "This invitation was sent to a different address.")
            .foregroundStyle(.primary)
        Text(signedInAs.map { "You're signed in as \($0). To accept, sign in with the address the invitation was sent to." }
                ?? "You're signed in with a different address. To accept, sign in with the address the invitation was sent to.")
            .foregroundStyle(.secondary)
        if onSwitchAccount != nil {
            Text("Switching signs you out of myClick on this device — you'll sign back in with your passkey. Your invitation is held while you do.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            actions(primary: ("Switch account", { onSwitchAccount?(organisationName) }))
        } else {
            actions()
        }
    }

    /// The signed-in address, trimmed and emptiness-guarded so a blank value falls back to the
    /// address-free sentence rather than rendering "You're signed in as .".
    private var signedInAs: String? {
        guard let email = session.email?.trimmingCharacters(in: .whitespacesAndNewlines),
              !email.isEmpty else { return nil }
        return email
    }

    // MARK: - Actions

    /// The action row. Founder decision (2026-08-15): the primary action and Close sit SIDE BY SIDE on
    /// one row. They used to be consecutive children of the card's own `VStack`, which stacked them —
    /// and put Close below whatever each state drew, so the accepted state showed Done above a Close
    /// that meant the same thing. Close now belongs to the row, and a state with a terminal action of
    /// its own switches it off.
    ///
    /// Both halves expand equally; the hierarchy is carried by the fill, not by the width. Close stays
    /// plain secondary text — the app reserves the filled accent for the ONE loud thing per surface.
    @ViewBuilder
    private func actions(primary: (title: String, run: () -> Void)? = nil,
                         primaryDisabled: Bool = false,
                         showsClose: Bool = true) -> some View {
        HStack(spacing: 12) {
            if let primary {
                Button(primary.title) { primary.run() }
                    .buttonStyle(.borderedProminent)
                    .disabled(primaryDisabled)
                    .frame(maxWidth: .infinity)
            }
            if showsClose {
                Button("Close") { dismiss() }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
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
        /// A39 — an ADDRESSED invitation presented by an account that is not the addressee. Distinct
        /// from `.failed`, which shows the server's sentence and offers a retry: retrying is exactly
        /// what will not help here, and the card offers a way through instead.
        case wrongAccount(organisationName: String?)
        case unavailable
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var accepting = false

    private let token: String
    private let isSignedIn: () -> Bool
    private let api: OrganisationInviteApi
    private var peekedName: String?

    /// A phase pinned by a DEBUG rig. Non-nil parks the model on that phase and makes `load()` a no-op,
    /// so `OrganisationInviteRig` can put any state of the card on the camera-less Simulator without a
    /// live token, a session, or a reachable backend. Always nil in the app.
    private let seededPhase: Phase?

    init(token: String,
         isSignedIn: @escaping () -> Bool,
         api: OrganisationInviteApi = Backend.api,
         seededPhase: Phase? = nil) {
        self.token = token
        self.isSignedIn = isSignedIn
        self.api = api
        self.seededPhase = seededPhase
        if let seededPhase { self.phase = seededPhase }
    }

    /// The peeked Organisation name, so a host can carry it across a sign-out and the gate can name what
    /// the user is mid-way through joining. Nil until the peek lands.
    var organisationName: String? { peekedName }

    func load() async {
        if let seededPhase { phase = seededPhase; return }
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
            phase = Self.isWrongAddressRefusal(error)
                ? .wrongAccount(organisationName: peekedName)
                : .failed(error.localizedDescription)
        }
    }

    /// Classify the addressee-guard refusal off the STABLE TOKEN the RPC puts in its message, not off
    /// the sentence around it.
    ///
    /// This is the house idiom (`authorize_stream_upload`'s `licence_lapsed`, read the same way by
    /// `SupabaseStreamRelayApiClient.classifyPublishError`). The structurally correct place for a machine
    /// key is Postgres DETAIL, and the RPC raises it there too — but PostgREST serialises DETAIL under
    /// the JSON key "details" while supabase-swift's `PostgrestError` declares `detail` with no
    /// CodingKeys, so the property is silently nil for every error this app sees. The token therefore
    /// also travels in the message, where the client can reach it. Deliberately NOT a match on the
    /// sentence: the sentence is copy and will be rewritten; `wrong_address` is the contract.
    /// `nonisolated` because it is a pure function over the error's text — no model state is read, so
    /// forcing a hop to the main actor would buy nothing and would put this behind an `await` for
    /// every caller and every test.
    nonisolated static func isWrongAddressRefusal(_ error: Error) -> Bool {
        "\(error)".contains("wrong_address")
            || error.localizedDescription.contains("wrong_address")
    }
}

protocol OrganisationInviteApi {
    func peekOrganisationInvitation(token: String) async throws -> OrganisationInvitationPeek?
    func acceptOrganisationInvitation(token: String) async throws -> UUID
}

extension ApiClient: OrganisationInviteApi {}
