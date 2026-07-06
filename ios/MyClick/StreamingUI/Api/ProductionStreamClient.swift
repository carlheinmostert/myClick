import Foundation

// MARK: - ProductionStreamClient — the NON-DEBUG home for the ring's live Stream client (#630)
//
// The three-surface ring (`RingNavShell`) is the DEFAULT camera shell and is mounted UNCONDITIONALLY from
// `MyClickApp.mainScene` — so it must compile into a Release archive. Its long-lived `StreamHolder` used to
// obtain the live relay client from `StreamingUIRig.liveStreamClient()`, but `StreamingUIRig.swift` is a
// file-level `#if DEBUG` dev rig (mock relay + launch-arg scaffolding). Reaching into it from the production
// shell meant the shell could only exist in Debug, and Release archives failed with
// `cannot find 'RingNavShell' in scope`. This factory lifts the REAL live-client construction OUT of that
// DEBUG rig into a production (non-`#if`) home, so the ring is release-buildable and wired to the real relay.
//
// It is the SAME client the in-app live Stream builds today — `SupabaseStreamRelayApiClient` constructed WITH
// `crypto: Backend.crypto` and NO seeded pocket. Concretely it reproduces `StreamingUIRoot.init`'s
// `forceLive:true` NON-seeded `else` branch (the real ring's path), which `StreamingUIRig.liveStreamClient()`
// mirrored for the ring:
//
//   - `crypto: Backend.crypto` is REQUIRED. `SupabaseStreamRelayApiClient.subscribedClicks()` uses it to read
//     the account's REAL streaming-enabled Clicks (`list_my_clicks`) and decrypt their names on-device, then
//     REPLACES its seed `clickWorld` with that real set. Without `crypto` the client falls back to the seed
//     world (the camera-less mock path), which would empty the ring's Stream.
//   - The seed `clickWorld` / `captureWorld` are therefore just pre-first-fetch placeholders; the account-driven
//     `subscribedClicks()` overwrites `clickWorld`, and the ring never publishes through THIS client (it
//     publishes from the camera's Light Table flick via the publish model), so an EMPTY seed is correct here —
//     no launch-arg / mock `StreamingLiveConfig` is needed on the production path.
//   - `currentGroupKeyVersionID` is the publish gate's `expected_*` resolver, only consulted on the
//     metadata-only stub publish fallback (crypto deps absent). On the real receive path it is unused. We back
//     it with the REAL held-key read (`Backend.crypto.heldGroupKeyVersion(forClick:)`) rather than the rig's
//     launch-arg map, so it is correct if ever consulted and fails loud (returns nil) when no key is held,
//     never wrong-keying a publish.
//
// This changes NO crypto scheme, relay protocol, or view-model — it is the identical construction, moved to a
// place a Release build can see. The dev `StreamingUIRig.liveStreamClient()` (launch-arg world for the
// camera-less sim rig) stays as-is in Debug.
enum ProductionStreamClient {
    /// Build the LONG-LIVED live Stream relay client for the production ring (`RingNavShell.StreamHolder`).
    /// Constructed ONCE per app session so the client + its in-memory decrypt/display caches survive surface
    /// switches; only the heavy `StreamView` mounts/unmounts with the ring surface.
    @MainActor
    static func liveStreamClient() -> SupabaseStreamRelayApiClient {
        // NON-seeded live composition (the real ring): empty seed worlds — `subscribedClicks()` replaces
        // `clickWorld` from the account's real streaming Clicks via `Backend.crypto`, and the ring never
        // publishes through this client — plus the real held-group-key-version resolver for the publish gate.
        SupabaseStreamRelayApiClient(
            clickWorld: [],
            captureWorld: [],
            currentGroupKeyVersionID: { clickID in
                // The Click's CURRENT held group-key version (the publish gate's `expected_*` arg). `nil` when
                // no key is held — the publish then fails loud rather than publishing wrong-keyed. Enclave read
                // may throw; treat a throw as "unknown" (nil), same fail-loud outcome as an absent key.
                (try? await Backend.crypto.heldGroupKeyVersion(forClick: clickID))??.versionID
            },
            crypto: Backend.crypto)
    }
}
