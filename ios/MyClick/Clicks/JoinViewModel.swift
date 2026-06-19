import Foundation

/// The peek -> preview -> join state machine behind `JoinView` (Plan 3). Membership only:
/// joining puts you in the Click as a member — it does NOT opt any child in or change what
/// the camera recognises (that is Plan 4). Both reads (`peek`) and the write (`join`) are
/// authenticated, so the model gates on a signed-in check first and re-`load`s once sign-in
/// lands. Fail-loud throughout — a failed peek or join lands in `.error`, never a silent
/// fallback, and the API is reached only through the narrow `InvitesApi` seam so the model
/// is unit-testable with a fake.
@MainActor
final class JoinViewModel: ObservableObject {
    enum State {
        case loading
        case needsSignIn
        case preview(PeekInviteRow)
        case invalid
        case joining
        case joined(String)   // Click name
        case error(String)
    }

    @Published private(set) var state: State = .loading

    private let token: String
    private let api: InvitesApi
    private let isSignedIn: () -> Bool

    init(token: String, api: InvitesApi = Backend.api, isSignedIn: @escaping () -> Bool) {
        self.token = token
        self.api = api
        self.isSignedIn = isSignedIn
    }

    /// Peek the invite (auth required). Call again after sign-in completes.
    func load() async {
        guard isSignedIn() else { state = .needsSignIn; return }
        state = .loading
        do {
            if let row = try await api.peekInvite(token: token) {
                state = .preview(row)
            } else {
                state = .invalid   // nil = expired/revoked/used-up/not-found
            }
        } catch {
            state = .error("Couldn't open this invite. Check your connection and try again.")
        }
    }

    func join() async {
        guard case .preview(let row) = state else { return }
        state = .joining
        do {
            _ = try await api.joinClick(inviteToken: token)
            state = .joined(row.clickName)
        } catch {
            state = .error("Couldn't join \(row.clickName). Please try again.")
        }
    }
}
