import Foundation
import Security
import os

/// The DURABLE home for a Click-invite token captured from an invite link while the app was not yet
/// able to act on it — almost always because the tapper is signed out and standing at the login gate.
///
/// ## What this replaces
///
/// The token used to live only in `@State private var pendingJoin` on the `MyClickApp` struct. That is
/// process memory with no persistence at all, so the invite survived exactly as long as the app stayed
/// foregrounded. A signed-out newcomer who tapped an invite, was sent to the gate, left for Mail to
/// fetch their sign-in link, and came back had silently lost the thing that brought them here — with
/// no error, because nothing failed. They simply arrived signed in and empty-handed, with no way to
/// find the Click again short of asking the inviter for another link.
///
/// The login-gate design calls the invite "the most persuasive thing that will ever happen to that
/// person". Dropping it in the one gap where the user is guaranteed to leave the app is the worst
/// possible place to drop it.
///
/// ## Why the Keychain and not `UserDefaults`
///
/// The house has both patterns and they are not interchangeable. `AppSettings` uses `UserDefaults` for
/// small non-sensitive preferences; `RosterCryptoKey` uses the Keychain with
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` for anything sensitive. This is the second kind.
///
/// The token is small and looks innocuous — a raw `invite.id` UUID — but it is a **bearer capability**:
/// whoever holds it can present it to `peek_invite` / `join_click` and ask to join that Click. It is
/// unsigned and not bound to an email, so possession is the whole of the authorisation. `UserDefaults`
/// is a plist in the app container that lands in **unencrypted device backups**, which is the wrong
/// resting place for a capability. The Keychain item here is device-only and non-synchronizable, so it
/// never rides out in a backup or to another device.
///
/// This is not a claim that the token is a high-value secret — it buys a *request* to join, and since
/// migration 0066 a fresh join lands `pending` with an admin still in the way. It is a claim that the
/// cheap option and the correct option cost the same here, so there is no reason to take the cheap one.
///
/// ## The four things it has to get right
///
/// 1. **Expire.** A stale bearer token must not sit on the device forever — see `Self.lifetime`.
/// 2. **Clear on sign-out.** Otherwise account B inherits account A's pending invite. See `clear()`.
/// 3. **Clear on a successful join**, so a consumed invite is not re-offered.
/// 4. **Stay out of logs.** No method here ever logs the token, and none ever will — see the note on
///    `Self.log`.
enum PendingInviteStore {
    /// A captured invite, exactly as much as the join sheet needs to reconstruct itself.
    ///
    /// `clickName` and `inviterName` are the SERVER-BLIND names the invite link itself carried (the
    /// `&c=` / `&i=` params — the inviter chose to tell the invitee out-of-band; the server never sees
    /// them). They are what lets the gate say "Kakak invited you" to someone who has not signed in yet
    /// and therefore cannot be told anything by the server. Both optional: an older token-only link
    /// leaves them nil and every consumer already falls back to name-free copy.
    struct PendingInvite: Equatable, Codable {
        let token: String
        let clickName: String?
        let inviterName: String?
        /// When this device captured the link — the clock the local TTL runs from. NOT the server's
        /// invite-creation time, which the device has no way to know. See `Self.lifetime`.
        let capturedAt: Date
    }

    /// How long a captured invite is held locally before it is treated as gone.
    ///
    /// Matched to the **7 days** the server defaults an invite's expiry to
    /// (`0061_create_invite_member_gated.sql`: `p_expiry timestamptz default (now() + interval '7 days')`).
    ///
    /// HONEST ABOUT WHAT THIS IS. The two clocks do not start together: the server's runs from invite
    /// CREATION, this one from link CAPTURE, and the device cannot see the former. So a link tapped on
    /// its sixth day is held locally for up to six days after the server has already stopped honouring
    /// it. That asymmetry is deliberate and safe, because this TTL is **not** an authority on validity —
    /// it is a housekeeping bound that stops a bearer token living on the device indefinitely. The
    /// server stays the only authority: an expired or revoked token fails its peek and `JoinView`
    /// already renders that honestly ("This invite is no longer valid. It may have expired or been
    /// revoked. Ask whoever invited you for a fresh link."). Fail-closed, with correct copy, already.
    static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    /// NEVER LOG THE TOKEN. Every message emitted here describes the OUTCOME (stored / restored /
    /// expired / cleared) and never the payload, the Click name, or the inviter name. A token in the
    /// device console is a bearer capability in the device console, readable from Xcode logs and
    /// sysdiagnose captures. `MyClickApp`'s magic-link handler already carries the same rule for the
    /// same reason ("SECURITY: never log `url`") — this is that discipline applied to the other
    /// credential-bearing URL the app handles.
    private static let log = Logger(subsystem: "camera.myclick", category: "Invites")

    private static let service = "camera.myclick.pending-invite"
    private static let account = "pending-invite.v1"

    // MARK: - API

    /// Persist a freshly-captured invite, replacing any previously held one.
    ///
    /// LAST ONE WINS, deliberately: if a user taps a second invite while a first is still pending, the
    /// one they just tapped is the one they meant. Holding a queue would mean choosing an order to
    /// present them in, and there is no reading of user intent that makes the older link the right
    /// answer.
    ///
    /// FAIL-SOFT BUT LOUD. This is called from `onOpenURL` / `onContinueUserActivity`, which cannot
    /// throw, and a Keychain refusal must not take down a deep-link open. A failure logs at `.error`
    /// and leaves the in-memory `pendingJoin` path working exactly as it did before this store existed
    /// — the invite still survives the current foreground session, it just loses its durability. That
    /// is a real degradation and it is recorded as one; it is not a silent fallback.
    ///
    /// `capturedAt` defaults to now and is only ever passed explicitly by tests, so the expiry path can
    /// be exercised end-to-end (store → load → dropped) without waiting a week or moving the clock.
    static func store(token: String, clickName: String?, inviterName: String?, capturedAt: Date = Date()) {
        let invite = PendingInvite(token: token,
                                   clickName: clickName,
                                   inviterName: inviterName,
                                   capturedAt: capturedAt)
        guard let payload = try? JSONEncoder().encode(invite) else {
            log.error("pending invite: could not encode — invite will not survive an app exit")
            return
        }
        do {
            try write(payload)
            log.log("pending invite: held for after sign-in")
        } catch {
            log.error("pending invite: keychain write failed (\(String(describing: error), privacy: .public)) — invite will not survive an app exit")
        }
    }

    /// The held invite, or `nil` when there is none or it has aged out.
    ///
    /// An expired invite is **cleared as a side effect of reading it**, so the stale token stops
    /// existing at the moment we first notice it rather than lingering until something else happens to
    /// write. That makes the read the enforcement point, which matters because reads are frequent
    /// (every gate dismissal) and writes are rare (only a link tap).
    static func load() -> PendingInvite? {
        guard let payload = read() else { return nil }
        guard let invite = try? JSONDecoder().decode(PendingInvite.self, from: payload) else {
            // Undecodable = unusable. Drop it rather than leave a permanently-failing item behind.
            log.error("pending invite: stored payload could not be decoded — dropping it")
            clear()
            return nil
        }
        guard !isExpired(invite) else {
            log.log("pending invite: expired after \(Int(Self.lifetime / 86_400), privacy: .public) days — dropping it")
            clear()
            return nil
        }
        return invite
    }

    /// True when `invite` has outlived `lifetime`.
    ///
    /// Pure and injectable-in-time so the expiry boundary is testable without waiting a week or
    /// stubbing the system clock. Uses an ABSOLUTE elapsed comparison rather than a calendar one: the
    /// bound is "seven days of holding a token", not "seven calendar days", so DST and timezone travel
    /// must not move it.
    ///
    /// A `capturedAt` in the FUTURE also counts as expired. That is not a hypothetical: a user who
    /// moves their device clock backwards after capturing an invite would otherwise hold it
    /// indefinitely, since the elapsed interval would never reach the lifetime. Treating an
    /// impossible timestamp as expired fails closed.
    static func isExpired(_ invite: PendingInvite, now: Date = Date()) -> Bool {
        let elapsed = now.timeIntervalSince(invite.capturedAt)
        return elapsed < 0 || elapsed >= lifetime
    }

    /// Drop any held invite. Idempotent — clearing nothing is not an error.
    ///
    /// CALLED ON SIGN-OUT, and that call is the load-bearing one. Without it the token outlives the
    /// account that captured it, and the next person to sign in on this device — a second parent on a
    /// shared phone, the next account on a test rig, a resold handset — is silently handed a pending
    /// invite belonging to someone else, and lands in a stranger's join flow. That is a genuine
    /// cross-account leak, and it went from theoretical to live the moment sign-out became reachable
    /// (`AuthSessionModel.raiseGate()`): before that, signing out and signing in as somebody else on
    /// one app run was not a route a user could actually walk.
    ///
    /// Also called on a SUCCESSFUL JOIN, so a consumed invite is not re-offered on the next launch.
    static func clear() {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        // `errSecItemNotFound` is the ordinary "nothing held" case, not a failure.
        guard status == errSecSuccess || status == errSecItemNotFound else {
            log.error("pending invite: keychain delete failed (OSStatus \(status, privacy: .public)) — a held invite may persist")
            return
        }
        if status == errSecSuccess { log.log("pending invite: cleared") }
    }

    // MARK: - Keychain

    /// The shared attribute set every operation matches on, so add / read / delete can never
    /// disagree about which item they mean (the `RosterCryptoKey` pattern).
    ///
    /// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` — readable only while the device is unlocked,
    /// and `ThisDeviceOnly` keeps it out of encrypted backups and off any restored device.
    /// `kSecAttrSynchronizable: false` — never iCloud Keychain. `ThisDeviceOnly` already implies both,
    /// but a bearer capability is worth stating twice rather than leaving to an implied default that a
    /// later edit could quietly change.
    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
    }

    private enum StoreError: Error {
        case delete(OSStatus)
        case add(OSStatus)
        case read(OSStatus)
    }

    private static func write(_ data: Data) throws {
        #if targetEnvironment(simulator)
        if SimulatorDevStoreKeys.isActive { simulatorFallback = data; return }
        #endif
        // Idempotent write: delete any prior item, then add — the same fail-loud delete guard
        // `RosterCryptoKey` uses, and for the same reason. Swallowing a failed delete can leave a
        // stale item alongside a fresh add, and TWO items matching one query is how a later
        // `SecItemCopyMatching` starts failing on an item we could previously read.
        let deleteStatus = SecItemDelete(baseQuery() as CFDictionary)
        guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
            throw StoreError.delete(deleteStatus)
        }
        var add = baseQuery()
        add[kSecValueData as String] = data
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw StoreError.add(status) }
    }

    private static func read() -> Data? {
        #if targetEnvironment(simulator)
        if SimulatorDevStoreKeys.isActive { return simulatorFallback }
        #endif
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            return item as? Data
        case errSecItemNotFound:
            return nil
        default:
            log.error("pending invite: keychain read failed (OSStatus \(status, privacy: .public))")
            return nil
        }
    }

    #if targetEnvironment(simulator)
    /// SIMULATOR-ONLY in-process fallback, mirroring `SimulatorDevStoreKeys` (issue #272) exactly.
    ///
    /// A plain `simctl install` launch has no Keychain entitlement, so `SecItemAdd` returns -34018 and
    /// this store would log a failure on every single link tap during simulator development — noise
    /// that trains you to ignore a message that is load-bearing on device. Two guards keep it from
    /// weakening the product: the whole property is `#if targetEnvironment(simulator)`, so it does not
    /// exist in a device or App Store build; and `isActive` is false under XCTest, so the tests below
    /// exercise the REAL Keychain path on CI rather than this shim.
    ///
    /// Process-lifetime only (not written to disk), so it does NOT reproduce the cross-launch
    /// durability this store exists to provide. Simulator persistence has to be judged under XCTest,
    /// which takes the real path.
    private nonisolated(unsafe) static var simulatorFallback: Data?

    /// Test-only reset of the simulator shim, so a test that runs outside XCTest-detection cannot leak
    /// state between cases. Harmless on the real path.
    static func resetSimulatorFallbackForTesting() { simulatorFallback = nil }
    #endif
}
