import Foundation

/// The crypto seam the join model depends on for the server-blind PENDING name (migration 0027 /
/// design §3.3). Named as a one-method protocol so the model is unit-testable with a double instead
/// of a live `CryptoCore` + Secure Enclave. `CryptoCore` implements it (`sealNameForInviter`), so the
/// production conformance adds nothing to its behaviour.
///
/// Not declared `Sendable` for the same reason as the other `CryptoCore` seams: the production
/// conformer is a reference type holding mutable key handles and is intentionally not `Sendable`.
protocol PendingNameSealing {
    /// ECIES-seal the joiner's display name under the inviter's identity public key (the wrap target
    /// from `peek_invite`), so only the inviter/admin's Secure Enclave can read the pending name.
    /// Throws on a malformed pubkey or a crypto error (fail-loud — never a plaintext name).
    func sealNameForInviter(_ name: String, inviterIdentityPubkey: Data) throws -> Data
}

extension CryptoCore: PendingNameSealing {}

/// The peek -> preview -> join state machine behind `JoinView` (Plan 3). Request only: since
/// migration 0017 a join is PENDING — it mints a pending membership and an admin admits you later
/// (PROTOCOL.md §6.2). It does NOT make you a member yet, does NOT opt any child in, and does NOT
/// change what the camera recognises (that is Plan 4). Both reads (`peek`) and the write (`join`) are
/// authenticated, so the model gates on a signed-in check first and re-`load`s once sign-in
/// lands. Fail-loud throughout — a failed peek or join lands in `.error`, never a silent
/// fallback, and the API is reached only through the narrow `InvitesApi` seam so the model
/// is unit-testable with a fake.
///
/// **Link-carried names (server-blind preview).** `peek_invite` returns only the id-stub placeholder
/// for the Click name (the real name is sealed under the group key a non-member doesn't hold), and the
/// link carries no group key — so the server CANNOT tell the previewer what Click this is or who
/// invited them. Instead the invite LINK carries both (`InviteLinks`'s `&c=` / `&i=` params), set by
/// the inviter's app from its own cleartext (it's a member, and it knows its own name). Those reach
/// `JoinView` via `linkClickName` / `linkInviterName` and drive the plain-English preview title. They
/// never touch our server (a `myclick://` link's query stays on-device), so this stays server-blind.
/// We deliberately do NOT read `peek_invite`'s `inviterNameCiphertext` for the preview — without the
/// group key it's inert (always fails closed).
///
/// **Server-blind pending name (migration 0027 / design §3.3).** After a successful join, the model
/// seals the joiner's OWN display name under the inviter's identity public key (returned by
/// `peek_invite`) and stores it via `set_pending_name`, so the admitting admin can see who they're
/// admitting before the group key is shared. This is BEST-EFFORT and fail-soft: the join already
/// succeeded, so a name-seal/-write failure must NOT fail the join — it just leaves the pending name
/// unset (the admit queue shows the id-stub placeholder for that row). A plaintext name is never sent
/// (the seal fails loud on a crypto error, which is caught here and skipped — never degraded to plaintext).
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
    /// Seals the joiner's pending name under the inviter's identity pubkey (server-blind §3.3).
    private let nameSealer: PendingNameSealing
    /// The joiner's own display name to seal as the pending name, resolved lazily (so the model
    /// doesn't read settings at init). Defaults to the account's stored "Your name" (or "You").
    private let displayName: () -> String
    /// ITEM 1: stash the link-carried Click name locally (server-blind, on-device) keyed by the joined
    /// Click id, so the "Awaiting approval" row in the Clicks list can show the real name instead of the
    /// opaque id-stub (`Click 6E6A`). A pending Click holds no group key, so its name ciphertext can't
    /// decrypt — this local stash is the only path to the name before admission, and it never touched our
    /// server (the link's `&c=` stays on-device). Injectable so a test can assert the stash without
    /// `UserDefaults`. Defaults to `AppSettings.storePendingClickName`.
    private let stashPendingClickName: (_ name: String, _ clickID: UUID) -> Void

    /// The Click name carried IN THE LINK (server-blind — never from the server, which only knows the
    /// id-stub placeholder). `nil` for an old token-only link; the preview then falls back to its
    /// honest, name-free, kind-framed copy. This is the only path that names the Click before joining.
    let linkClickName: String?
    /// The inviter's display name carried IN THE LINK (server-blind). `nil` for an old link or when
    /// the inviter chose not to name themselves. Do NOT use `peek_invite`'s inviter ciphertext for the
    /// preview — the link carries no group key, so that path is inert (always fails closed).
    let linkInviterName: String?

    init(token: String,
         clickName: String? = nil,
         inviterName: String? = nil,
         api: InvitesApi = Backend.api,
         isSignedIn: @escaping () -> Bool,
         nameSealer: PendingNameSealing = Backend.crypto,
         displayName: @escaping () -> String = JoinViewModel.storedDisplayName,
         stashPendingClickName: @escaping (_ name: String, _ clickID: UUID) -> Void = { name, clickID in
             AppSettings.storePendingClickName(name, forClick: clickID)
         }) {
        self.token = token
        self.linkClickName = clickName
        self.linkInviterName = inviterName
        self.api = api
        self.isSignedIn = isSignedIn
        self.nameSealer = nameSealer
        self.displayName = displayName
        self.stashPendingClickName = stashPendingClickName
    }

    /// The default display-name resolver used when no caller supplies one — the project's "never a
    /// blank form" default ("You"). The real per-account name is supplied by the construction site,
    /// which has the signed-in account id in hand (see `MyClickApp` — it reads `AppSettings`). Marked
    /// `nonisolated` so it can be a default for the non-isolated `displayName` closure parameter.
    nonisolated static func storedDisplayName() -> String {
        AccountProvisioner.defaultDisplayName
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
            let joinedClickID = try await api.joinClick(inviteToken: token)
            // ITEM 1: stash the link-carried Click name locally, keyed by the joined Click id, so the
            // "Awaiting approval" row in the Clicks list shows the real name (not the opaque id-stub).
            // Server-blind — the name came from the invite link's `&c=`, never from our server, and a
            // pending Click holds no group key to decrypt the canonical name. Only stash when the link
            // actually carried a name (an old token-only link leaves it nil → the row keeps the stub).
            if let linkClickName, !linkClickName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                stashPendingClickName(linkClickName, joinedClickID)
            }
            // Server-blind pending name (§3.3): seal own name under the inviter's identity pubkey and
            // store it, so the admin sees who's waiting. BEST-EFFORT — the join already succeeded, so
            // a failure here must not fail the join (it just leaves the pending name unset).
            await writePendingName(inviterPubkeyBase64: row.inviterIdentityPubkeyBase64)
            NotifKeyCacheRefresher.scheduleRefresh()
            // The invite has been SPENT — drop the durable copy now rather than waiting for the sheet
            // to be dismissed (which also clears it). A bearer capability should stop existing the
            // moment it stops being needed, not whenever the user next taps Done — or kills the app
            // on the confirmation screen and leaves a spent token held for the rest of its seven days.
            PendingInviteStore.clear()
            // Prefer the link-carried Click name (server-blind, the inviter told us) over the server's
            // id-stub placeholder, so the confirmation can name what you asked to join in English.
            state = .joined(linkClickName ?? row.clickNamePlaceholder)
        } catch {
            state = .error("Couldn't join \(linkClickName ?? row.clickNamePlaceholder). Please try again.")
        }
    }

    /// Seal the joiner's display name under the inviter's identity pubkey and store it as the pending
    /// name (§3.3). Fail-soft: any failure (no pubkey, malformed pubkey, crypto error, RPC error) is
    /// swallowed — the join already succeeded; the pending name simply stays unset and the admit queue
    /// shows the id-stub placeholder. A plaintext name is NEVER sent (the seal fails loud on a crypto
    /// error, which is caught here, not degraded).
    private func writePendingName(inviterPubkeyBase64: String?) async {
        guard let inviterPubkeyBase64,
              let pubkey = Data(base64Encoded: inviterPubkeyBase64, options: .ignoreUnknownCharacters),
              let sealed = try? nameSealer.sealNameForInviter(displayName(), inviterIdentityPubkey: pubkey)
        else { return }
        try? await api.setPendingName(inviteToken: token, nameCiphertextBase64: sealed.base64EncodedString())
    }
}
