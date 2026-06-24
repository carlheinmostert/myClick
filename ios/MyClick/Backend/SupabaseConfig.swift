import Foundation

/// Where the app's backend lives, and the public client key it presents.
///
/// ## ENVIRONMENT SELECTION (Debug → staging, Release → production)
///
/// This file is the single place the backend pointer lives — nothing else in the app
/// hard-codes a URL or key. It is **environment-aware**, selected at compile time by the
/// `DEBUG` flag (which the project sets for the Debug build configuration):
///
///  - **Debug builds** (dev / simulator / dev-device) point at the Supabase **staging
///    branch** (`gjwsgizrruxhviuffhqj`). Staging carries the in-progress Clicks
///    migrations (0016/0017 — the Clicks reads / invite / admit RPCs) ahead of the
///    staging→main promotion gate, so day-to-day development hits the backend that has
///    the feature.
///  - **Release builds** (App Store / TestFlight) point at the Supabase **production
///    project** (`wmfunnzchykqkkeuqmev`), unchanged. Production only carries schema +
///    RPCs that have been promoted through the staging→main gate.
///
/// To send Debug back at production (or otherwise flip the environment) the change is a
/// **one-line revert**: collapse the `#if DEBUG` so both branches read the production
/// values, or drop the staging branch entirely.
///
/// The `publishableKey` in both environments is a **public** client key (Supabase's
/// `sb_publishable_…` format), safe to embed in the binary and to commit: it is the
/// anon/publishable role and carries no privilege beyond what RLS + the RPC door allow.
/// It is NOT a service-role key (those must never ship in a client). With the deny-all
/// schema, even this key can only reach the database through the enumerated
/// `SECURITY DEFINER` RPCs. The staging key matches the production key's *type* (modern
/// `sb_publishable_…`, not the legacy JWT anon key) so the two environments are
/// consistent.
enum SupabaseConfig {
    #if DEBUG || MYCLICK_STAGING
    // Dev flavour (any Debug build, OR a Release dev build that defines MYCLICK_STAGING — e.g. the
    // beta_dev dev-TestFlight lane) → STAGING branch, so a dev QA build never touches production data and
    // always has the in-progress (staging-only) RPCs. Was `#if DEBUG`, which sent a Release-built dev
    // TestFlight at production — wrong on both counts.
    static let url = URL(string: "https://gjwsgizrruxhviuffhqj.supabase.co")!
    static let publishableKey = "sb_publishable_UBTV0PYsxviCGeo0kWJKEg_JE6Gb3YD"
    #else
    // Release → PRODUCTION project. Unchanged — only promoted schema + RPCs live here.
    static let url = URL(string: "https://wmfunnzchykqkkeuqmev.supabase.co")!
    static let publishableKey = "sb_publishable_LxriyJ_LahmbDzwrSy82sA_WXD9m2Wr"
    #endif

    /// Human-readable name of the backend this build talks to. "staging" in Debug,
    /// "production" otherwise. Surfaced next to the build number (Settings > Developer)
    /// so a staging build is never mistaken for production during testing.
    #if DEBUG || MYCLICK_STAGING
    static let environmentName = "staging"
    #else
    static let environmentName = "production"
    #endif

    /// True while the app is pointed at a non-production Supabase branch. Lets dev-only
    /// UI (e.g. a Settings > Developer readout) surface "you are on staging" so a
    /// staging build is never mistaken for production. Derived from the URL so it can
    /// never drift from the actual pointer above.
    static var isStagingBranch: Bool {
        url.host != "wmfunnzchykqkkeuqmev.supabase.co"
    }
}
