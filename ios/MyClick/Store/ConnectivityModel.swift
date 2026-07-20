import Foundation
import os

/// The app-level online / offline state machine (Feature K14 — Offline Mode).
///
/// The promise (Carl): when we hold a usable local session (a saved account) but cannot reach the
/// server, we do NOT trap the user behind the blocking "Sign-in timed out" gate. We ENGAGE OFFLINE
/// MODE — the camera runs on last-known Click data (the `ClicksHubSnapshot` + `RosterStore` caches
/// that launch already hydrates before any network), local capture + on-device recognition +
/// develop-to-My-Photos stay live, and only server-dependent actions (streaming-publish to Clicks,
/// governance RPCs) are blocked. Those blocked actions FAIL LOUD — no silent fallback.
///
/// This model owns nothing the caches don't; it is a thin, published coordinator that (a) lets the
/// auth seam choose offline mode over the blocking gate when a fallback exists, (b) is consulted by
/// the publish/stream gate to fail loud, and (c) surfaces the offline indicator on the top My Clicks
/// button. Design: docs/engineering/offline-mode-design.md.
@MainActor
final class ConnectivityModel: ObservableObject {
    enum Mode: Equatable {
        /// Normal — server reachable, session live. The resting, default state.
        case online
        /// A saved session is held but the server is unreachable; the app runs on the cached
        /// snapshot + local roster. Durable — stays until a successful re-engage, so the user is
        /// never bounced in and out on every failed background request.
        case offlineEngaged
        /// A re-engage attempt is in flight (top-button tap or "Try again"). Transient.
        case retrying
    }

    /// The single published state the UI and the publish/stream gate branch on.
    @Published private(set) var mode: Mode = .online

    /// True whenever we are not fully online (offline-engaged OR mid-retry). Gate call sites read this.
    var isOffline: Bool { mode != .online }

    /// The re-engage runner, injected so the app root wires it to the real
    /// `refreshAndProvision → refreshRoster → sync` path and tests pass a deterministic one. Returns
    /// `true` on a successful reconnect. Defaults to a no-op that fails (stays offline) so a preview /
    /// test without wiring is inert rather than falsely reporting success.
    private var reengageRunner: () async -> Bool

    private static let log = Logger(subsystem: "camera.myclick", category: "Connectivity")

    init(reengage: @escaping () async -> Bool = { false }) {
        self.reengageRunner = reengage
    }

    /// Set the re-engage runner after construction — the app root does this so the runner can drive the
    /// shared session + viewfinder, both constructed alongside this model in `init()`. Idempotent to call.
    func setReengage(_ runner: @escaping () async -> Bool) {
        reengageRunner = runner
    }

    /// Enter offline mode — called from the auth/launch failure seam ONLY when a saved session /
    /// usable cache exists to fall back on. Idempotent: a no-op if already offline. Logs loudly so the
    /// transition is never silent.
    func engageOffline() {
        guard mode != .offlineEngaged else { return }
        mode = .offlineEngaged
        Self.log.error("offline mode engaged — running on last-known Click data; publish/stream blocked until reconnect")
    }

    /// Attempt to re-engage online mode — Carl's "tapping it re-engages online mode" and the banner's
    /// "Try again". Runs the injected idempotent reconnect path. On success → `.online`; on failure →
    /// back to `.offlineEngaged` (never a silent success). Guards against overlapping attempts.
    func reengage() async {
        guard mode != .retrying else { return }
        let previous = mode
        mode = .retrying
        let reconnected = await reengageRunner()
        if reconnected {
            mode = .online
            Self.log.log("reconnected — online mode restored")
        } else {
            // Stay offline if we came from offline; if we somehow retried from online, fall back to
            // online (the reconnect runner is the authority, but we never invent a worse state).
            mode = previous == .online ? .online : .offlineEngaged
            Self.log.error("re-engage failed — staying offline")
        }
    }

    /// Return to online mode when connectivity is restored out-of-band (e.g. a background hub sync
    /// succeeded on its own). Idempotent. This is why the user does not HAVE to tap the button — but
    /// the tap is always available.
    func markOnline() {
        guard mode != .online else { return }
        mode = .online
        Self.log.log("online mode restored (background sync)")
    }

    /// Drop offline mode on SIGN-OUT, returning to the resting `.online` default.
    ///
    /// NOT the same event as `markOnline()`, which means "connectivity came back on its own" — hence a
    /// separate method rather than a shared one, so neither log line lies about what happened. Nothing
    /// here claims the server is reachable. Offline mode simply stops APPLYING: its premise is "a saved
    /// session is held but the server is unreachable, so run on the cached snapshot", and sign-out
    /// destroys the session half of that. The gate is up and the camera is stopped, so there is nothing
    /// left to run offline.
    ///
    /// `.online` is the right resting state to return to rather than some third "unknown" case: if the
    /// user signs back in while still genuinely offline, the auth path re-engages offline mode by
    /// itself through `AuthSessionModel.engageOfflineIfPossible`. Idempotent.
    func disengageOfflineForSignOut() {
        guard mode != .online else { return }
        mode = .online
        Self.log.log("offline mode dropped — signed out; no session left to run on cached Click data")
    }
}

/// Client-side gate for server-dependent actions (streaming-publish to Clicks, governance RPCs) while
/// offline (Feature K14). Mirrors the established `ClicksHubFreshnessGate` pattern: throw a plain,
/// user-facing `LocalizedError` rather than pretend to succeed. Local develop-to-My-Photos is NOT
/// gated here — it is a purely on-device save and stays live offline (see design §7–§8).
@MainActor
enum OfflineActionGate {
    struct Blocked: LocalizedError {
        /// A short verb phrase for what was attempted, e.g. "send this to your Click".
        let action: String
        var errorDescription: String? {
            "You're offline — myClick can't \(action) until you're back online. You can still take photos and save them to your Photos."
        }
    }

    /// Throw if offline. Call at the top of any server-dependent action (publish/stream/governance).
    static func requireOnline(_ connectivity: ConnectivityModel, toBeAbleTo action: String) throws {
        guard !connectivity.isOffline else { throw Blocked(action: action) }
    }
}
