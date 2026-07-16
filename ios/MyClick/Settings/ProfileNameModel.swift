import Foundation

/// The narrow surface the "Your name" field depends on — exactly the server-blind display-name
/// writes (migration 0027) plus the Clicks read used to fan the name out to co-members. Named as a
/// protocol so the model is unit-testable with a double instead of a live `SupabaseClient`. `ApiClient`
/// already implements all three, so the conformance adds nothing.
protocol DisplayNameWriteApi: Sendable {
    /// Set the caller's own display name (sealed under the vault key, base64) — the SELF path.
    ///
    /// #813 — the trailing structured params (migration 0079) carry the account holder's first name +
    /// surname, sealed under the SAME vault key. They are spelled out here rather than left to
    /// `ApiClient`'s default arguments: a protocol witness must match the FULL parameter list, and a
    /// default argument does NOT satisfy a shorter requirement.
    ///
    /// Callers pass `nil` today, deliberately. The PERSON (the child) is the entity #813 captures — that
    /// is the family-roster story. The ACCOUNT holder's structured name has no capture surface yet: the
    /// "Your name" field is one free-text box, and splitting it into first + surname would mean GUESSING
    /// where a person's surname starts, which we will not do to someone's own name. A dedicated
    /// first/surname Settings field belongs with the school admin-match work (#818/#819), which is what
    /// actually needs it. The RPC reads `nil` as "leave unchanged", so passing it can never wipe a value
    /// that surface later sets.
    func setMyDisplayName(nameCiphertextBase64: String,
                          firstNameCiphertextBase64: String?,
                          surnameCiphertextBase64: String?) async throws
    /// Set the caller's own member name in a Click (sealed under that group key, base64) — the
    /// CO-MEMBER path; called per active-member Click so the member list updates.
    func setMemberName(clickID: UUID, nameCiphertextBase64: String) async throws
    /// The caller's Clicks (to find the active memberships to fan the member name out to).
    func listMyClicks() async throws -> [MyClickRow]
}

extension ApiClient: DisplayNameWriteApi {}

/// The crypto seam the "Your name" field depends on — seal the display name under the vault key
/// (self) and under each Click's group key (co-members). Named as a protocol so the model is
/// unit-testable with a double instead of a live `CryptoCore` + Secure Enclave. `CryptoCore`
/// implements both, so the production conformance adds nothing. Not `Sendable` for the same reason
/// as the other `CryptoCore` seams (a reference type holding mutable key handles).
protocol DisplayNameSealing {
    /// Seal the account's own display name under the vault key (the SELF path, §3.1). Fail-loud.
    func sealOwnDisplayName(_ name: String) throws -> Data
    /// Seal the member's own name under a Click's group key (the CO-MEMBER path, §3.2). Throws if the
    /// account holds no group key for the Click (`NoCurrentGroupKeyError`) — that Click is skipped.
    func sealMemberName(_ name: String, forClick clickID: UUID) async throws -> Data
}

extension CryptoCore: DisplayNameSealing {}

/// The "Your name" inline-field model (server-blind account display name, migration 0027 / design
/// §3.1–§3.2). Backs the Account section's editable name row in `SettingsView`.
///
/// One edit does two server-blind writes:
///   1. **SELF** — seals the name under the account's VAULT key → `set_my_display_name`, so it
///      resolves on every device the account signs into (cross-device self-view);
///   2. **CO-MEMBERS** — for each Click the account is an ACTIVE member of, seals the name under that
///      Click's GROUP key → `set_member_name`, so the member list shows the real name.
/// The local plaintext name is the device source of truth (`AppSettings`), edited inline; it is
/// sealed before any RPC — a plaintext name NEVER leaves the device.
///
/// **Fail-loud on the self write, fail-soft on the fan-out.** The self write is the load-bearing one
/// (it is the cross-device record) — a failure surfaces a message. The per-Click member-name writes
/// are best-effort: a Click whose group key isn't held (e.g. a pending membership) is skipped, and a
/// transient RPC failure on one Click does not block the others or the self write. The local name is
/// stored first so the field shows the new value immediately and across launches even if a write lags.
@MainActor
final class ProfileNameModel: ObservableObject {
    /// The name shown in the field — seeded from the local store (or the default), edited inline.
    @Published var name: String
    /// A failed SELF write surfaces here (fail-loud); cleared on the next successful save.
    @Published private(set) var saveFailure: String?
    /// True while a save is in flight (disables re-entrancy; the field stays editable).
    @Published private(set) var saving = false

    private let accountID: UUID
    private let api: DisplayNameWriteApi
    private let sealer: DisplayNameSealing
    /// Persist the local plaintext source (so the field survives relaunch); defaults to AppSettings.
    private let persistLocal: (String, UUID) -> Void

    init(accountID: UUID,
         api: DisplayNameWriteApi = Backend.api,
         sealer: DisplayNameSealing = Backend.crypto,
         persistLocal: @escaping (String, UUID) -> Void = { name, id in
             AppSettings.storeDisplayName(name, forAccount: id)
         }) {
        self.accountID = accountID
        self.api = api
        self.sealer = sealer
        self.persistLocal = persistLocal
        // Seed from the local source, or the project's "never a blank form" default.
        self.name = AppSettings.storedDisplayName(forAccount: accountID) ?? AccountProvisioner.defaultDisplayName
    }

    /// Commit the current `name`: store it locally, then do the two server-blind writes. Called on
    /// focus-out (no Save button — the house rule). A blank/whitespace name is ignored (the field
    /// keeps its last value; we never persist an empty name). Idempotent-ish: re-saving the same name
    /// re-seals and re-writes (cheap; the server stores fresh ciphertext).
    func commit() async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        name = trimmed
        guard !saving else { return }
        saving = true
        defer { saving = false }

        // 1. Local source first — the field shows the new value immediately and across launches.
        persistLocal(trimmed, accountID)

        // 2. SELF write (fail-loud) — seal under the vault key, store via set_my_display_name.
        do {
            let selfCiphertext = try sealer.sealOwnDisplayName(trimmed)
            // #813 — nil structured name: the account holder has no first/surname capture surface yet, and
            // nil means "leave unchanged" server-side (see `DisplayNameWriteApi.setMyDisplayName`).
            try await api.setMyDisplayName(nameCiphertextBase64: selfCiphertext.base64EncodedString(),
                                           firstNameCiphertextBase64: nil,
                                           surnameCiphertextBase64: nil)
            saveFailure = nil
        } catch {
            // Fail-loud: the self write is the cross-device record. The local name is already stored,
            // so the field is right; surface that the server didn't take it.
            saveFailure = "Saved on this device. We'll sync your name when you're back online."
        }

        // 3. CO-MEMBER fan-out (fail-soft) — for each ACTIVE-member Click, seal under that group key
        //    and write set_member_name. A Click whose group key isn't held is skipped; one Click's
        //    failure never blocks the others. Best-effort — the member list updates as keys allow.
        await fanOutMemberName(trimmed)
    }

    /// Seal `name` under each ACTIVE-member Click's group key and write it as the member name. Each
    /// Click is independent and fail-soft: a Click whose group key isn't held (a pending membership,
    /// or a not-yet-distributed key) is skipped, and a per-Click RPC failure is swallowed.
    private func fanOutMemberName(_ trimmed: String) async {
        await Self.fanOutMemberName(trimmed, api: api, sealer: sealer)
    }

    /// Static fan-out used both by `commit()` and by the launch-time reconcile (`reconcileMemberName`).
    /// For each ACTIVE-member Click, seal `name` under that Click's group key and write the member
    /// name. Fail-soft per Click: a Click whose group key isn't held (a pending membership, or a key
    /// not yet distributed to this member) is skipped; one Click's RPC failure never blocks the others.
    static func fanOutMemberName(_ name: String, api: DisplayNameWriteApi, sealer: DisplayNameSealing) async {
        let clicks: [MyClickRow]
        do {
            clicks = try await api.listMyClicks()
        } catch {
            return   // can't enumerate Clicks right now → the member-list fan-out simply waits
        }
        for click in clicks where click.state == .active {
            // Skip a Click whose group key isn't held — sealMemberName throws then; that's fine.
            guard let sealed = try? await sealer.sealMemberName(name, forClick: click.clickID) else { continue }
            try? await api.setMemberName(
                clickID: click.clickID, nameCiphertextBase64: sealed.base64EncodedString())
        }
    }

    /// Seed the account's display name from the signed-in email when none is stored yet (issue #609).
    /// Persists locally, writes `set_my_display_name` (fail-soft), and is idempotent — a no-op when a
    /// name was already saved in Settings. Run after key bootstrap so the vault seal succeeds, and
    /// before the first Click is minted so the creator's member name is not the bare `"You"` default.
    static func ensureDefaultDisplayName(
        accountID: UUID,
        email: String,
        api: DisplayNameWriteApi = Backend.api,
        sealer: DisplayNameSealing = Backend.crypto,
        persistLocal: @escaping (String, UUID) -> Void = { name, id in
            AppSettings.storeDisplayName(name, forAccount: id)
        }
    ) async {
        guard AppSettings.storedDisplayName(forAccount: accountID) == nil else { return }
        let name = AccountProvisioner.defaultDisplayName(fromEmail: email)
        guard !name.isEmpty else { return }
        persistLocal(name, accountID)
        // SELF write (fail-soft) — must never block sign-in; local store is the source for reconcile.
        guard let selfCiphertext = try? sealer.sealOwnDisplayName(name) else { return }
        // #813 — nil structured name (no account-holder capture surface yet; nil = leave unchanged).
        try? await api.setMyDisplayName(nameCiphertextBase64: selfCiphertext.base64EncodedString(),
                                        firstNameCiphertextBase64: nil,
                                        surnameCiphertextBase64: nil)
    }

    /// Launch-time (and post-admission) reconcile of the account's member name across every Click it
    /// is now an ACTIVE member of (migration 0027 / design §7 item 3). This is the seam that names a
    /// freshly-ADMITTED member to their co-members: at admission the admin distributes the group key
    /// to the new member, but the admin can't seal the member's NAME for them — only the member's own
    /// device can. Called on launch, foreground, and when the Members list loads so admission while the
    /// app is running doesn't wait for a relaunch. Idempotent and fail-soft: a Click whose key isn't
    /// held yet is skipped and retried on the next trigger. No-op when the account has set no name.
    static func reconcileMemberName(
        accountID: UUID,
        api: DisplayNameWriteApi = Backend.api,
        sealer: DisplayNameSealing = Backend.crypto
    ) async {
        // Only reconcile a name the account actually set — never seal the bare "You" default into a
        // shared Click on a silent launch (that would mislabel a member who never chose a name).
        guard let name = AppSettings.storedDisplayName(forAccount: accountID), !name.isEmpty else { return }
        await fanOutMemberName(name, api: api, sealer: sealer)
    }

    /// Reconcile the account's member name for ONE Click — the targeted path used when the Members
    /// list loads (so a freshly-admitted member seals their name as soon as they open the roster,
    /// without fanning out to every Click). Same fail-soft / idempotent contract as the full fan-out.
    static func reconcileMemberName(
        forClick clickID: UUID,
        accountID: UUID,
        api: DisplayNameWriteApi = Backend.api,
        sealer: DisplayNameSealing = Backend.crypto
    ) async {
        guard let name = AppSettings.storedDisplayName(forAccount: accountID), !name.isEmpty else { return }
        guard let sealed = try? await sealer.sealMemberName(name, forClick: clickID) else { return }
        try? await api.setMemberName(clickID: clickID, nameCiphertextBase64: sealed.base64EncodedString())
    }
}
