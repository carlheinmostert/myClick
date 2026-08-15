import Foundation
import Security

/// Durable home for an Organisation invitation token captured while signed out (A20).
/// Same Keychain posture as ``PendingInviteStore``: the token is a capability.
///
/// ## Two slots, and the second one is a named exception (A39)
///
/// The PENDING slot holds an invitation the way `PendingInviteStore` holds a Click invite: it is a
/// per-ACCOUNT bearer capability, not per-device state, so `AuthSessionModel.raiseGate()` clears it on
/// every sign-out and nothing of one account's is left sitting in front of the next.
///
/// The HANDOVER slot deliberately survives exactly one sign-out, and it exists for one flow: a person
/// taps an Organisation invitation while signed in on the WRONG account, the server refuses them
/// because the address does not match, and they choose to sign out and come back on the invited
/// address. Clearing the token there would end the journey at the moment the user agreed to complete
/// it — they would sign back in and meet a gate with nothing behind it.
///
/// WHY THAT IS NOT THE LEAK THE PENDING SLOT'S RULE GUARDS AGAINST. See ADR-0060, which owns this
/// exception; the short version is three properties, all of which have to hold:
///
///   1. **The user asked for it.** The handover is written only by an explicit tap on an offer that
///      says it will sign them out. Nothing writes it in the background, and a plain sign-out from
///      Settings writes nothing.
///   2. **The token is no longer a bearer credential.** A39 made `accept_organisation_invitation`
///      check the ADDRESS FIRST for an addressed invitation, ahead of the membership read, so
///      whoever ends up signed in can only redeem it if their own confirmed address is the
///      addressee's — being a member, or an admin, does not change the answer. Every Organisation
///      invitation mintable today is addressed (A22 retired the unaddressed cohort link and
///      `create_organisation_invitation` raises), so carrying the token hands the next account no
///      authority it would not have had by tapping the link itself.
///   3. **It is bounded twice over.** `handoverWindow` is short, and `consumeHandover()` is
///      one-shot — reading it deletes it. Two sign-outs cannot carry one token, and neither can a
///      handover left overnight.
///
/// If any of those three ever stops being true, this slot has to go, not be patched.
enum PendingOrganisationInviteStore {
    struct Pending: Equatable, Codable {
        let token: String
        let capturedAt: Date
        /// The Organisation name from the peek, when the app had already peeked. Lets the sign-in gate
        /// name what the user is mid-way through joining. Never an ADDRESS: the gate may name the
        /// Organisation, and must never name the address the invitation was sent to.
        var organisationName: String?
    }

    static let lifetime: TimeInterval = 14 * 24 * 60 * 60

    /// How long a handover stays live. Short on purpose: this is a journey in progress, not an
    /// invitation in storage. The round trip is a passkey prompt or an emailed link, both minutes at
    /// most, and nothing is lost if it lapses — the invitation itself is still in the invitee's inbox
    /// and re-tapping the link starts again cleanly.
    static let handoverWindow: TimeInterval = 60 * 60

    private static let service = "camera.myclick.ios.pending-organisation-invite"
    private static let account = "pending"
    private static let handoverAccount = "handover"

    // MARK: - The pending slot

    static func store(token: String, organisationName: String? = nil) {
        write(Pending(token: token, capturedAt: Date(), organisationName: organisationName),
              to: account)
    }

    static func load() -> Pending? {
        guard let pending = read(from: account) else { return nil }
        if Date().timeIntervalSince(pending.capturedAt) > lifetime {
            clear()
            return nil
        }
        return pending
    }

    static func clear() {
        delete(from: account)
    }

    // MARK: - The handover slot (A39)

    /// Park an invitation across a user-initiated sign-out. See the note on the type — this is the
    /// named exception to "a pending invite must not outlive the session that captured it", and it is
    /// only correct because an addressed invitation is not a bearer token.
    static func beginHandover(token: String, organisationName: String?) {
        write(Pending(token: token, capturedAt: Date(), organisationName: organisationName),
              to: handoverAccount)
    }

    /// Read the handover WITHOUT consuming it, for surfaces that only render it — the sign-in gate
    /// naming the Organisation the user is part-way into joining.
    static func peekHandover() -> Pending? {
        guard let pending = read(from: handoverAccount) else { return nil }
        if Date().timeIntervalSince(pending.capturedAt) > handoverWindow {
            clearHandover()
            return nil
        }
        return pending
    }

    /// Read the handover and DELETE it, in one step. One-shot by construction: a second sign-out in the
    /// same journey finds nothing to carry, which is the bound that keeps this from becoming a token
    /// that follows the device around.
    static func consumeHandover() -> Pending? {
        guard let pending = peekHandover() else { return nil }
        clearHandover()
        return pending
    }

    static func clearHandover() {
        delete(from: handoverAccount)
    }

    // MARK: - Keychain

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func write(_ pending: Pending, to account: String) {
        guard let data = try? JSONEncoder().encode(pending) else { return }
        SecItemDelete(query(account) as CFDictionary)
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func read(from account: String) -> Pending? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data,
              let pending = try? JSONDecoder().decode(Pending.self, from: data)
        else { return nil }
        return pending
    }

    private static func delete(from account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
