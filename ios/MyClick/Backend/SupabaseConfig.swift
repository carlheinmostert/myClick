import Foundation

/// Where the app's backend lives, and the public client key it presents.
///
/// ## DEV / staging-branch — swap to production at promotion
///
/// These values point at the Supabase **staging branch** (`gjwsgizrruxhviuffhqj`),
/// because that is where the full Slice-2 schema + RPC surface currently lives
/// (migrations `0005`–`0012`). The production project (`wmfunnzchykqkkeuqmev`) has
/// only the 2a schema until Carl promotes the RPC layer through the staging→main gate.
///
/// **At promotion, swap both fields below** to the production project ref's URL and
/// its publishable key, and update this doc-comment. This is the single place the
/// pointer lives — nothing else in the app hard-codes a URL or key.
///
/// The `publishableKey` is a **public** client key (Supabase's `sb_publishable_…`
/// format), safe to embed in the binary: it is the anon/publishable role and carries
/// no privilege beyond what RLS + the RPC door allow. It is NOT a service-role key
/// (those must never ship in a client). With the deny-all schema, even this key can
/// only reach the database through the enumerated `SECURITY DEFINER` RPCs.
enum SupabaseConfig {
    /// The Supabase project URL.
    ///
    /// DEV / staging-branch: `gjwsgizrruxhviuffhqj`. Swap to the production project
    /// URL at promotion.
    static let url = URL(string: "https://gjwsgizrruxhviuffhqj.supabase.co")!

    /// The publishable (public) client key. Safe to embed — see the type doc-comment.
    ///
    /// DEV / staging-branch key. Swap to the production project's publishable key at
    /// promotion. This is the modern `sb_publishable_…` key, preferred over the legacy
    /// JWT anon key (independent rotation, better security posture).
    static let publishableKey = "sb_publishable_UBTV0PYsxviCGeo0kWJKEg_JE6Gb3YD"

    /// True while the app is pointed at a non-production Supabase branch. Lets dev-only
    /// UI (e.g. a Settings > Developer readout) surface "you are on staging" so a
    /// staging build is never mistaken for production. Derived from the URL so it can
    /// never drift from the actual pointer above.
    static var isStagingBranch: Bool {
        url.host == "gjwsgizrruxhviuffhqj.supabase.co"
    }
}
