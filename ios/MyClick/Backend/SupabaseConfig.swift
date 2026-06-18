import Foundation

/// Where the app's backend lives, and the public client key it presents.
///
/// ## PRODUCTION
///
/// These values point at the Supabase **production project** (`wmfunnzchykqkkeuqmev`).
/// Production now carries the full schema + RPC surface (the Slice-2 RPC layer was
/// promoted through the staging→main gate), so the app talks to it directly. This is
/// the single place the backend pointer lives — nothing else in the app hard-codes a
/// URL or key.
///
/// The `publishableKey` is a **public** client key (Supabase's `sb_publishable_…`
/// format), safe to embed in the binary and to commit: it is the anon/publishable role
/// and carries no privilege beyond what RLS + the RPC door allow. It is NOT a
/// service-role key (those must never ship in a client). With the deny-all schema,
/// even this key can only reach the database through the enumerated `SECURITY DEFINER`
/// RPCs.
enum SupabaseConfig {
    /// The Supabase project URL (production, `wmfunnzchykqkkeuqmev`).
    static let url = URL(string: "https://wmfunnzchykqkkeuqmev.supabase.co")!

    /// The publishable (public) client key for the production project. Safe to embed
    /// and commit — see the type doc-comment. This is the modern `sb_publishable_…`
    /// key, preferred over the legacy JWT anon key (independent rotation, better
    /// security posture).
    static let publishableKey = "sb_publishable_LxriyJ_LahmbDzwrSy82sA_WXD9m2Wr"

    /// True while the app is pointed at a non-production Supabase branch. Lets dev-only
    /// UI (e.g. a Settings > Developer readout) surface "you are on staging" so a
    /// staging build is never mistaken for production. Derived from the URL so it can
    /// never drift from the actual pointer above. False now that the app points at the
    /// production project.
    static var isStagingBranch: Bool {
        url.host != "wmfunnzchykqkkeuqmev.supabase.co"
    }
}
