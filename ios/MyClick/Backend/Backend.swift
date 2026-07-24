import Foundation
import Supabase
import RecognitionKit

/// The single shared Supabase client, configured from `SupabaseConfig`.
///
/// This is the one place the `SupabaseClient` is constructed; `AuthService` and
/// `ApiClient` are built on top of it. Keeping the client a single shared instance
/// means one session (one auth token) is reused across every RPC call — the
/// `auth.uid()` the RPCs resolve is the signed-in account.
///
/// The client never touches tables directly. Reads and writes go through the typed
/// `ApiClient`, which calls the enumerated `SECURITY DEFINER` RPCs via `.rpc(...)`.
/// The deny-all schema makes that the only path that works anyway (CLAUDE.md: "no
/// direct DB access"; data-model.md §2, the RPC door).
enum Backend {
    /// The process-wide Supabase client, pointed at the configured project.
    static let client = SupabaseClient(
        supabaseURL: SupabaseConfig.url,
        supabaseKey: SupabaseConfig.publishableKey
    )

    /// The auth surface (magic-link sign-in, session, sign-out).
    static let auth = AuthService(client: client)

    /// The passkey (WebAuthn) surface — registration and sign-in (ADR-0017). Passkeys are the
    /// PRIMARY credential; `auth`'s magic link is the recovery / bootstrap rail. `@MainActor`,
    /// constructed lazily on first access on the main actor.
    @MainActor static let passkey = PasskeyService(client: client)

    /// The typed RPC gateway. Every app-domain read/write goes through here.
    static let api = ApiClient(client: client)

    /// The deployment world resolver (PROTOCOL.md §2 / §2.1 / §11.2.1, ADR-0051, migration 0091). Resolves
    /// this deployment's `world_id` ONCE at launch (`resolve()`) and pins it, then serves it SYNCHRONOUSLY
    /// (`requireCurrent()`) to the Stream-crypto seal/open paths, which bind it into `AAD_base` and every
    /// HKDF salt. Reads its one RPC (`get_world_id`) through the shared `ApiClient` (which conforms to
    /// `WorldApi`). Constructing it does NO network — only `resolve()` does — so it is safe to build here;
    /// the launch task calls `resolve()` on STAGING only (production has no `world` row until its own
    /// deliberate §11.2.1 break, so a Release build never resolves and Stream crypto stays on the legacy
    /// constant — see `SupabaseStreamRelayApiClient.streamWorldID()`).
    static let worldResolver = WorldResolver(api: api)

    /// The RPC-backed Storage Port, wrapped to serve cached group-key wraps + roster ciphertext offline.
    static let storagePort: StoragePort = CachingStoragePort(live: ApiClientStoragePort(api: api))

    /// Cached membership + premises listings for the recognition union (offline hub resilience).
    static let cachedMemberships = CachedMembershipListing(live: api)
    static let cachedPremises = CachedPremisesListing(live: api)

    /// The owner-path crypto composition root (PROTOCOL.md §3/§4/§10), wired to the caching
    /// RPC-backed Storage Port. This is the one place `CryptoCore` is constructed for app
    /// code: it mints/loads the Secure-Enclave identity key + iCloud-escrowed vault key and
    /// pushes only opaque ciphertext across the port (`CachingStoragePort` → family-6 RPCs).
    static let crypto = CryptoCore(storagePort: storagePort)

    /// Provisions the backend account after sign-in (data-model.md §7.2 + §7.4). Ties
    /// `crypto.bootstrap()` (mint/load keys, get the identity public key) to
    /// `api.createAccount(...)` (mint the account row + publish the key), then — Slice 1 —
    /// `api.createClick(...)` + `GroupKeyService.createAndDistribute(...)` to give the account
    /// its first family Click with group-key v1 held by self. Both steps are idempotent and
    /// fail-loud; the home (family) Click id is persisted via `AppSettings` (the v1 idempotency
    /// bridge + the self-enrolment target — NOT the camera's recognition context).
    static let provisioner = AccountProvisioner(crypto: crypto, api: api, clickApi: api, clicksRead: api)

    /// Writes a freshly-enrolled person to the backend as E2EE ciphertext and opts them into the
    /// account's home (family) Click — the ATOMIC enrolment write (migration 0036). Computes all
    /// crypto in memory (seal templates + name + age under one content key, vault wrap, held
    /// group-key fetch, group wrap) then makes ONE transactional `enrol_person` RPC (person +
    /// guardianship + embeddings + APPROVED opt-in + both wraps, all-or-nothing). The caller writes
    /// the local roster ONLY on success (local-write-last). Reuses the same `crypto` + `api`.
    static let enrolmentWriter = EnrolmentBackendWriter(crypto: crypto, personApi: api, optInApi: api, enrolApi: api)

    /// The single shared on-device location resolver for the premises-scoped recognition union
    /// (recognition-union spec §5). Foreground + camera-active only, *When In Use* only; the
    /// resolved coordinate NEVER leaves the device. One shared instance so the same coarse fix
    /// drives every recognition refresh while the camera is the active surface. On the simulator
    /// (no real GPS) this simply never produces a fix — premises-gated Clicks then fail-closed out,
    /// which is the expected sim behaviour; the geo decision is sim-tested via the pure evaluator.
    static let location = CoreLocationProvider()

    /// The embedder model version, as the wire string the family-6 `store_embedding` RPC stamps
    /// on each template (data-model.md §7.7). Derived from the single source of truth
    /// (`MobileFaceNetEmbedder.modelVersion`, an Int) so the wire tag and the model can never
    /// drift apart — bump the Int and this string follows. The matching read path (Slice 3)
    /// reads it back from the roster ciphertext rows.
    static let embedderModelVersion = "mfn-v\(MobileFaceNetEmbedder.modelVersion)"
}
