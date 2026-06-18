import Foundation
import Supabase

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

    /// The typed RPC gateway. Every app-domain read/write goes through here.
    static let api = ApiClient(client: client)
}
