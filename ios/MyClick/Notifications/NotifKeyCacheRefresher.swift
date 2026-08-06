import Foundation
import CryptoKit
import os
import NotificationCryptoKit

private let nseCacheWarmFailureDefaultsKey = "nseCacheWarmFailed"

/// Outcome of warming the NSE wrapped-key cache for one Click — surfaced in Settings + Stream diagnostics.
struct NSEWarmOutcome: Sendable {
    let clickID: UUID
    var wrapsFetched: Int = 0
    var versionsUnwrapped: Int = 0
    var fileExists: Bool = false
    var entryCount: Int = 0
    var succeeded: Bool = false
    var errorMessage: String?
    /// Transient URLSession blip (-1001 timeout, -1005 connection lost, -1009 offline).
    var failureIsTransient: Bool = false

    var settingsSummary: String {
        var parts = [
            "click=\(clickID.uuidString.prefix(8))",
            "wraps=\(wrapsFetched)",
            "unwrapped=\(versionsUnwrapped)",
            "exists=\(fileExists)",
            "entries=\(entryCount)",
        ]
        if let errorMessage { parts.append("err=\(errorMessage)") }
        return parts.joined(separator: " ")
    }
}

/// Refreshes the wrapped-group-key cache the Notification Service Extension reads (ADR-0030).
@MainActor
final class NotifKeyCacheRefresher {

    private static let log = Logger(subsystem: "camera.myclick", category: "notif-cache")

    /// Coalesces concurrent refresh requests; a waiter that arrives mid-flight schedules a follow-up pass.
    private static var inFlightRefresh: Task<Void, Never>?
    private static var needsFollowUpRefresh = false

    /// Coalesces concurrent Stream-entry warm passes (RingNavShell + StreamView `.task` + launch).
    private static var inFlightWarm: Task<Void, Never>?
    private static var needsFollowUpWarm = false

    private let api: ApiClient
    private let crypto: CryptoCore

    init(api: ApiClient = Backend.api, crypto: CryptoCore = Backend.crypto) {
        self.api = api
        self.crypto = crypto
    }

    /// Best-effort async refresh — safe from any call site after membership or key changes.
    nonisolated static func scheduleRefresh() {
        Task { @MainActor in
            await coalescedRefresh()
        }
    }

    /// Await a full cache refresh — use on Stream entry and before backgrounding so the NSE cache is
    /// populated before the device locks.
    nonisolated static func awaitRefresh() async {
        await coalescedRefresh()
    }

    /// Warm the NSE cache for every active streaming Click — blocks until each Click is written or fails
    /// loud. Use on Stream `.task` before display-cache-only warming (which never unwraps group keys).
    /// Concurrent callers coalesce into one in-flight pass (cold-launch notification tap can hit this from
    /// launch, RingNavShell, and StreamView at once). Returns immediately when signed out.
    nonisolated static func warmCacheForStreamClicks(
        api: ApiClient = Backend.api,
        crypto: CryptoCore = Backend.crypto,
        auth: AuthService = Backend.auth,
        syncHubFirst: Bool = true
    ) async {
        // A signed-out device holds no group keys, so there is genuinely nothing to warm — this is
        // the correct outcome, not a degraded fallback. Without it the pass runs anyway and spends
        // 10s polling `waitForBootstrap` for a crypto bootstrap no account can satisfy, which is
        // the window the coalescing defect above needed in order to run away.
        guard await auth.isSignedIn() else {
            Self.log.notice("warmCacheForStreamClicks: signed out — nothing to warm")
            return
        }
        await coalescedWarm(api: api, crypto: crypto, syncHubFirst: syncHubFirst)
    }

    /// Runs one warm pass at a time. A caller arriving mid-flight waits for the pass already running
    /// and asks the leader for one more afterwards — it never starts a pass itself, and it never
    /// re-enters this function.
    ///
    /// That last rule is load-bearing. The follower branch used to recurse, and because the
    /// recursive call was awaited, no frame in the chain ever unwound: a follower set
    /// `needsFollowUpWarm`, immediately read back the flag it had just set, cleared it, and called
    /// itself — re-entering while the leader still held `inFlightWarm`, so it took the same branch
    /// again. On a signed-out launch `performWarmCacheForStreamClicks` holds `inFlightWarm` for a
    /// full 10s (it polls for a crypto bootstrap that can never complete without an account), which
    /// left a wide window for all six launch call sites to pile into that branch. Async frames
    /// accumulated until iOS jetsammed the app for exceeding its per-process memory cap — the
    /// iPhone 12 mini launch kill, and the sustained main-thread CPU burn on larger-cap devices.
    @MainActor
    private static func coalescedWarm(
        api: ApiClient,
        crypto: CryptoCore,
        syncHubFirst: Bool
    ) async {
        if let leader = inFlightWarm {
            // Follower: ask for a follow-up pass, wait for the leader, return. Hold the task in a
            // local so the await does not re-read a static that the leader may have cleared.
            needsFollowUpWarm = true
            await leader.value
            return
        }
        repeat {
            // Cleared before the pass, so only callers arriving DURING it can request a follow-up.
            needsFollowUpWarm = false
            let task = Task {
                await performWarmCacheForStreamClicks(api: api, crypto: crypto, syncHubFirst: syncHubFirst)
            }
            inFlightWarm = task
            await task.value
            // Cleared before the follow-up test (no suspension point between the two on @MainActor),
            // so a caller arriving from here on becomes the next leader rather than awaiting a task
            // that has already finished. Terminates because each arrival buys at most one more pass.
            inFlightWarm = nil
        } while needsFollowUpWarm
    }

    nonisolated private static func performWarmCacheForStreamClicks(
        api: ApiClient,
        crypto: CryptoCore,
        syncHubFirst: Bool
    ) async {
        await waitForBootstrap(crypto: crypto, label: "warmCacheForStreamClicks")
        guard crypto.isBootstrapped else {
            let msg = "warmCacheForStreamClicks: crypto not bootstrapped"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return
        }
        guard NotifCache.appGroupContainerURL() != nil else {
            let msg = "warmCacheForStreamClicks: app group container unavailable"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return
        }
        let probeOK = NotifCache.writeProbeFile()
        if syncHubFirst, let accountID = await AuthServiceAccountIDProvider().currentAccountID() {
            await ClicksHubSyncCoordinator.shared.sync(accountID: accountID)
        }
        let rows: [MyClickRow]
        let cachedRows = await MainActor.run { ClickNameCache.shared.rows }
        if !cachedRows.isEmpty {
            rows = cachedRows
        } else {
            do {
                rows = try await listMyClicksWithTransientRetry(api: api)
            } catch {
                let msg = "warmCacheForStreamClicks: listMyClicks failed: \(error)"
                Self.log.error("\(msg, privacy: .public)")
                await recordFailure(msg)
                return
            }
        }
        let targets = rows.filter { $0.state == .active && $0.streamingEnabled }
        guard !targets.isEmpty else {
            let msg = "warmCacheForStreamClicks: no active streaming clicks (total active=\(rows.filter { $0.state == .active }.count))"
            Self.log.notice("\(msg, privacy: .public)")
            await recordFailure(msg)
            return
        }
        var warmed = 0
        var lastHardFailure: String?
        for row in targets {
            let outcome = await warmCacheForClick(
                row.clickID,
                clickNameCiphertextBase64: row.nameCiphertextBase64,
                api: api,
                crypto: crypto)
            if outcome.succeeded {
                warmed += 1
            } else if let err = outcome.errorMessage, !outcome.failureIsTransient {
                lastHardFailure = err
            }
        }
        if warmed > 0 {
            await recordSuccess(clickCount: warmed, probeOK: probeOK)
        } else if let lastHardFailure {
            await recordFailure(
                "warmCacheForStreamClicks: \(lastHardFailure)")
        } else {
            Self.log.notice(
                "warmCacheForStreamClicks: transient network only — NSE warm deferred (\(targets.count, privacy: .public) target(s))"
            )
            let cachedEntries = NotifCache.read().entries.count
            if NotifCache.fileExistsOnDisk(), cachedEntries > 0 {
                await recordSuccess(clickCount: cachedEntries, probeOK: probeOK)
            }
        }
    }

    /// One retry on transient iOS URLSession blips (-1001 timeout, -1005 connection lost, -1009 offline).
    /// RPC POSTs do not get supabase-swift's GET retry, and cold-launch Stream entry can overlap hub reads.
    nonisolated private static func listMyClicksWithTransientRetry(
        api: ApiClient,
        maxAttempts: Int = 2
    ) async throws -> [MyClickRow] {
        try await withTransientRetry(label: "listMyClicks", maxAttempts: maxAttempts) {
            try await api.listMyClicks()
        }
    }

    nonisolated private static func fetchMyGroupKeyWrapsWithTransientRetry(
        api: ApiClient,
        clickID: UUID,
        maxAttempts: Int = 2
    ) async throws -> [GroupKeyWrapRow] {
        try await withTransientRetry(label: "fetch_my_group_key_wraps", maxAttempts: maxAttempts) {
            try await api.fetchMyGroupKeyWraps(clickID: clickID)
        }
    }

    nonisolated private static func withTransientRetry<T>(
        label: String,
        maxAttempts: Int = 2,
        operation: () async throws -> T
    ) async throws -> T {
        var lastError: Error?
        for attempt in 0..<maxAttempts {
            do {
                return try await operation()
            } catch {
                lastError = error
                guard attempt < maxAttempts - 1, isTransientURLSessionError(error) else { throw error }
                Self.log.notice(
                    "\(label, privacy: .public) transient failure (attempt \(attempt + 1, privacy: .public)/\(maxAttempts, privacy: .public)); retrying: \(String(describing: error), privacy: .public)"
                )
                try? await Task.sleep(nanoseconds: 350_000_000 * UInt64(attempt + 1))
            }
        }
        throw lastError ?? URLError(.unknown)
    }

    nonisolated private static func hasCachedEntries(for clickID: UUID) -> Bool {
        NotifCache.read().entries.contains { $0.clickID == clickID }
    }

    nonisolated private static func isTransientURLSessionError(_ error: Error) -> Bool {
        func matches(_ err: Error) -> Bool {
            let ns = err as NSError
            if ns.domain == NSURLErrorDomain,
               ns.code == NSURLErrorTimedOut
                   || ns.code == NSURLErrorNetworkConnectionLost
                   || ns.code == NSURLErrorNotConnectedToInternet {
                return true
            }
            if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error, matches(underlying) {
                return true
            }
            if let rpc = err as? RpcError, matches(rpc.underlying) {
                return true
            }
            return false
        }
        return matches(error)
    }

    /// Fetch group-key wraps via RPC, unwrap with the identity key, persist wrapped keys for the NSE, and
    /// verify the App Group file contains them. Does not rely on hub snapshot or in-memory held-key maps.
    @discardableResult
    nonisolated static func warmCacheForClick(
        _ clickID: UUID,
        clickNameCiphertextBase64: String? = nil,
        api: ApiClient = Backend.api,
        crypto: CryptoCore = Backend.crypto
    ) async -> NSEWarmOutcome {
        var outcome = NSEWarmOutcome(clickID: clickID)
        await waitForBootstrap(crypto: crypto, label: "warmCacheForClick")
        guard crypto.isBootstrapped else {
            outcome.errorMessage = "crypto not bootstrapped"
            let msg = "warmCacheForClick: \(outcome.errorMessage!) click=\(clickID.uuidString)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return outcome
        }
        guard NotifCache.appGroupContainerURL() != nil else {
            outcome.errorMessage = "app group container unavailable"
            let msg = "warmCacheForClick: \(outcome.errorMessage!) click=\(clickID.uuidString)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return outcome
        }
        NotificationKey.ensureAccessibleAfterFirstUnlock()
        _ = NotifCache.reapplyProtectionIfPresent()

        let wrapRows: [GroupKeyWrapRow]
        do {
            wrapRows = try await fetchMyGroupKeyWrapsWithTransientRetry(api: api, clickID: clickID)
            outcome.wrapsFetched = wrapRows.count
            Self.log.notice(
                "warmCacheForClick: fetch_my_group_key_wraps click=\(clickID.uuidString, privacy: .public) rows=\(wrapRows.count, privacy: .public)"
            )
        } catch {
            outcome.errorMessage = "fetch_my_group_key_wraps failed: \(error)"
            let msg = "warmCacheForClick: \(outcome.errorMessage!) click=\(clickID.uuidString)"
            if isTransientURLSessionError(error) {
                outcome.failureIsTransient = true
                if hasCachedEntries(for: clickID) {
                    outcome.succeeded = true
                    outcome.fileExists = NotifCache.fileExistsOnDisk()
                    outcome.entryCount = NotifCache.read().entries.filter { $0.clickID == clickID }.count
                    Self.log.notice(
                        "\(msg) — transient; reusing \(outcome.entryCount, privacy: .public) cached entr(ies) click=\(clickID.uuidString, privacy: .public)"
                    )
                } else {
                    Self.log.notice("\(msg) — transient; no cached entries yet click=\(clickID.uuidString, privacy: .public)")
                }
                return outcome
            }
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return outcome
        }

        guard !wrapRows.isEmpty else {
            outcome.errorMessage = "zero wrap rows from RPC"
            let msg = "warmCacheForClick: \(outcome.errorMessage!) click=\(clickID.uuidString)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return outcome
        }

        let unwrapped: [GroupKeyVersionRef]
        let failures: [CryptoCore.GroupKeyWrapUnwrapFailure]
        do {
            (unwrapped, failures) = try crypto.unwrapHeldGroupKeyWrapRows(wrapRows)
            outcome.versionsUnwrapped = unwrapped.count
        } catch {
            outcome.errorMessage = "identity unwrap: \(error)"
            let msg = "warmCacheForClick: \(outcome.errorMessage!) click=\(clickID.uuidString) wrapRows=\(wrapRows.count)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return outcome
        }

        if failures.isEmpty == false {
            let detail = failures.map {
                "\($0.groupKeyVersionID.uuidString.prefix(8)):\($0.reason)"
            }.joined(separator: "; ")
            Self.log.error(
                "warmCacheForClick: \(failures.count, privacy: .public) unwrap failure(s) click=\(clickID.uuidString, privacy: .public): \(detail, privacy: .public)"
            )
        }

        guard !unwrapped.isEmpty else {
            outcome.errorMessage = "all \(wrapRows.count) wrap(s) failed identity unwrap"
            let msg = "warmCacheForClick: \(outcome.errorMessage!) click=\(clickID.uuidString)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return outcome
        }

        let cacheWrite = writeWrappedKeysToNotifCache(
            unwrapped,
            clickID: clickID,
            clickNameCiphertextBase64: clickNameCiphertextBase64)

        outcome.fileExists = cacheWrite.fileExists
        outcome.entryCount = NotifCache.read().entries.count
        let cached = unwrapped.allSatisfy {
            NotifCache.entry(clickID: clickID, groupKeyVersionID: $0.versionID) != nil
        }

        guard cacheWrite.ok, outcome.fileExists, cached else {
            outcome.errorMessage =
                "verify FAILED \(cacheWrite.summary) cached=\(cached) path=\(NotifCache.pathFingerprint())"
            let msg = "warmCacheForClick: \(outcome.errorMessage!) click=\(clickID.uuidString)"
            Self.log.error("\(msg, privacy: .public)")
            await recordFailure(msg)
            return outcome
        }

        outcome.succeeded = true
        Self.log.notice(
            "warmCacheForClick: OK click=\(clickID.uuidString, privacy: .public) wraps=\(outcome.wrapsFetched, privacy: .public) unwrapped=\(outcome.versionsUnwrapped, privacy: .public) entries=\(outcome.entryCount, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
        )
        return outcome
    }

    /// Eagerly cache one or more held group-key versions immediately after a successful unwrap (Stream,
    /// roster decrypt, etc.). Writes synchronously on the caller's thread so the App Group file exists
    /// before the user can background or lock the device.
    nonisolated static func cacheHeldVersions(
        _ versions: [GroupKeyVersionRef],
        clickID: UUID,
        clickNameCiphertextBase64: String? = nil
    ) {
        guard !versions.isEmpty else { return }
        _ = writeWrappedKeysToNotifCache(
            versions,
            clickID: clickID,
            clickNameCiphertextBase64: clickNameCiphertextBase64)
    }

    /// DEBUG / Settings manual warm — sync hub, warm all streaming clicks, return a human readout.
    nonisolated static func warmNowForSettings() async -> String {
        await warmCacheForStreamClicks(syncHubFirst: true)
        let rows: [MyClickRow]
        do {
            rows = try await Backend.api.listMyClicks()
        } catch {
            return "listMyClicks failed: \(error)"
        }
        let targets = rows.filter { $0.state == .active && $0.streamingEnabled }
        var lines: [String] = []
        for row in targets {
            let outcome = await warmCacheForClick(
                row.clickID,
                clickNameCiphertextBase64: row.nameCiphertextBase64)
            lines.append(outcome.settingsSummary)
        }
        if lines.isEmpty {
            lines.append("no active streaming clicks")
        }
        let probe = FileManager.default.fileExists(atPath: NotifCache.probeFileURL()?.path ?? "")
        lines.append("totalEntries=\(NotifCache.read().entries.count) path=\(NotifCache.pathFingerprint()) warm.ok=\(probe)")
        return lines.joined(separator: "\n")
    }

    /// Same one-pass-at-a-time contract as `coalescedWarm`, and the same rule: a follower waits and
    /// returns, it never re-enters. This path carried the identical unbounded-recursion defect, but
    /// was far less likely to run away in practice — `refresh()` guards on `crypto.isBootstrapped`
    /// and returns immediately rather than polling for it, so the in-flight window a follower could
    /// arrive in is narrow. Corrected the same way regardless; see `coalescedWarm` for the full
    /// account of why re-entry was unbounded.
    private static func coalescedRefresh() async {
        if let leader = inFlightRefresh {
            needsFollowUpRefresh = true
            await leader.value
            return
        }
        repeat {
            needsFollowUpRefresh = false
            let task = Task { @MainActor in
                await NotifKeyCacheRefresher().refresh()
            }
            inFlightRefresh = task
            await task.value
            inFlightRefresh = nil
        } while needsFollowUpRefresh
    }

    /// Wrap recovered group keys under the notification public key and upsert into the App Group cache.
    @discardableResult
    nonisolated private static func writeWrappedKeysToNotifCache(
        _ versions: [GroupKeyVersionRef],
        clickID: UUID,
        clickNameCiphertextBase64: String?
    ) -> NotifCache.WriteOutcome {
        guard NotifCache.appGroupContainerURL() != nil else {
            let msg = "app group container unavailable"
            Self.log.error(
                "writeWrappedKeysToNotifCache: \(msg, privacy: .public) click=\(clickID.uuidString, privacy: .public)"
            )
            return NotifCache.WriteOutcome(ok: false, stage: "container", errorMessage: msg)
        }
        NotificationKey.ensureAccessibleAfterFirstUnlock()
        _ = NotifCache.reapplyProtectionIfPresent()

        let notifPublicKey: P256.KeyAgreement.PublicKey
        do {
            notifPublicKey = try NotificationKey.loadOrCreatePublicKey()
        } catch {
            let ns = error as NSError
            let msg = "notification key load/create failed: \(ns.domain) code=\(ns.code) \(ns.localizedDescription)"
            Self.log.error(
                "writeWrappedKeysToNotifCache: \(msg, privacy: .public) click=\(clickID.uuidString, privacy: .public)"
            )
            return NotifCache.WriteOutcome(ok: false, stage: "notificationKey", errorMessage: msg)
        }

        // The world every Stream seal binds (ADR-0054 §5), recorded so the NSE can run the cross-world check
        // the app runs. `nil` when this client has not pinned one yet — written honestly rather than
        // defaulted; the extension then declines the thumbnail instead of skipping a check silently, and the
        // next warm (every launch) fills it in.
        let worldID = StreamCryptoWorld.pinned()

        var entries: [NotifCacheEntry] = []
        var wrapFailures: [String] = []
        for gkv in versions {
            do {
                let wrapped = try KeyWrap.wrap(gkv.key.symmetricKey, under: notifPublicKey)
                entries.append(NotifCacheEntry(
                    clickID: clickID,
                    groupKeyVersionID: gkv.versionID,
                    wrappedGroupKeyB64: wrapped.base64EncodedString(),
                    clickNameCiphertextB64: clickNameCiphertextBase64,
                    worldID: worldID))
            } catch {
                let ns = error as NSError
                let detail = "\(gkv.versionID.uuidString.prefix(8)): \(ns.domain) code=\(ns.code) \(ns.localizedDescription)"
                wrapFailures.append(detail)
                Self.log.error(
                    "writeWrappedKeysToNotifCache: notification wrap failed click=\(clickID.uuidString, privacy: .public) \(detail, privacy: .public)"
                )
            }
        }
        guard !entries.isEmpty else {
            let msg = wrapFailures.isEmpty
                ? "zero entries after wrap (\(versions.count) version(s))"
                : "zero entries after wrap; failures: \(wrapFailures.joined(separator: "; "))"
            Self.log.error(
                "writeWrappedKeysToNotifCache: \(msg, privacy: .public) click=\(clickID.uuidString, privacy: .public)"
            )
            return NotifCache.WriteOutcome(ok: false, stage: "wrap", errorMessage: msg)
        }

        let outcome = NotifCache.upsertWithOutcome(entries)
        let total = NotifCache.read().entries.count
        if outcome.ok {
            Self.rememberClickNameIfDecryptable(clickID: clickID, clickNameCiphertextBase64: clickNameCiphertextBase64)
            Self.log.notice(
                "writeWrappedKeysToNotifCache: upserted \(entries.count, privacy: .public) click=\(clickID.uuidString, privacy: .public) total=\(total, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
            )
        } else {
            Self.log.error(
                "writeWrappedKeysToNotifCache: FAILED \(outcome.summary, privacy: .public) click=\(clickID.uuidString, privacy: .public) total=\(total, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
            )
        }
        return outcome
    }

    /// When the app warms NotifCache, also seed the plaintext Live Activity name store if decryptable.
    nonisolated private static func rememberClickNameIfDecryptable(
        clickID: UUID,
        clickNameCiphertextBase64: String?
    ) {
        guard let ciphertextB64 = clickNameCiphertextBase64,
              let ciphertext = Data(base64Encoded: ciphertextB64, options: .ignoreUnknownCharacters),
              let notifPriv = NotificationKey.privateKeyIfPresent(),
              let entry = NotifCache.read().entries.first(where: { $0.clickID == clickID }),
              let wrappedGroupKey = Data(base64Encoded: entry.wrappedGroupKeyB64, options: .ignoreUnknownCharacters),
              let groupKey = try? NotificationCryptoKit.KeyWrap.unwrap(wrappedGroupKey, with: notifPriv),
              let plaintext = try? NotificationCryptoKit.BlobCrypto.open(ciphertext, with: groupKey),
              let name = String(data: plaintext, encoding: .utf8),
              !name.isEmpty else {
            return
        }
        LiveActivityClickNameCache.remember(clickID: clickID, name: name)
    }

    nonisolated private static func waitForBootstrap(crypto: CryptoCore, label: String, maxAttempts: Int = 100) async {
        for attempt in 0..<maxAttempts where !crypto.isBootstrapped {
            if attempt == maxAttempts - 1 {
                Self.log.error("\(label, privacy: .public): crypto still not bootstrapped after \(maxAttempts * 100, privacy: .public)ms")
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    nonisolated private static func recordFailure(_ message: String) async {
        UserDefaults.standard.set(message, forKey: nseCacheWarmFailureDefaultsKey)
        await MainActor.run { NotifCacheWarmDiagnostics.shared.recordFailure(message) }
    }

    nonisolated private static func recordSuccess(clickCount: Int, probeOK: Bool) async {
        UserDefaults.standard.removeObject(forKey: nseCacheWarmFailureDefaultsKey)
        await MainActor.run {
            NotifCacheWarmDiagnostics.shared.recordSuccess(
                clickCount: clickCount,
                pathFP: NotifCache.pathFingerprint(),
                probeOK: probeOK)
        }
    }

    func refresh() async {
        guard crypto.isBootstrapped else {
            Self.log.notice("refresh: crypto not bootstrapped — leaving cache as-is")
            return
        }

        NotificationKey.ensureAccessibleAfterFirstUnlock()
        _ = NotifCache.reapplyProtectionIfPresent()

        let rows: [MyClickRow]
        do {
            rows = try await api.listMyClicks()
        } catch {
            Self.log.notice("refresh: listMyClicks failed — leaving cache as-is: \(String(describing: error), privacy: .public)")
            return
        }

        let activeRows = rows.filter { $0.state == .active }
        // The world every Stream seal binds (ADR-0054 §5), recorded against each entry so the NSE can run the
        // same cross-world check the app runs. This path can afford to await a resolve; `nil` (a world that
        // genuinely cannot be obtained) is written honestly, and the extension then declines the thumbnail
        // rather than skipping the check silently.
        let worldID = try? await StreamCryptoWorld.resolved()

        var entries: [NotifCacheEntry] = []
        for row in activeRows {
            let wrapRows: [GroupKeyWrapRow]
            do {
                wrapRows = try await Self.fetchMyGroupKeyWrapsWithTransientRetry(api: api, clickID: row.clickID)
            } catch {
                Self.log.notice("refresh: fetch_my_group_key_wraps failed click=\(row.clickID, privacy: .public): \(String(describing: error), privacy: .public)")
                continue
            }
            guard !wrapRows.isEmpty else { continue }

            let heldVersions: [GroupKeyVersionRef]
            do {
                (heldVersions, _) = try crypto.unwrapHeldGroupKeyWrapRows(wrapRows)
            } catch {
                Self.log.notice("refresh: unwrap failed click=\(row.clickID, privacy: .public): \(String(describing: error), privacy: .public)")
                continue
            }
            guard !heldVersions.isEmpty else { continue }

            let notifPublicKey: P256.KeyAgreement.PublicKey
            do {
                notifPublicKey = try NotificationKey.loadOrCreatePublicKey()
            } catch {
                Self.log.error("refresh: notification key load/create failed: \(String(describing: error), privacy: .public)")
                return
            }

            for gkv in heldVersions {
                do {
                    let wrapped = try KeyWrap.wrap(gkv.key.symmetricKey, under: notifPublicKey)
                    entries.append(NotifCacheEntry(
                        clickID: row.clickID,
                        groupKeyVersionID: gkv.versionID,
                        wrappedGroupKeyB64: wrapped.base64EncodedString(),
                        clickNameCiphertextB64: row.nameCiphertextBase64,
                        worldID: worldID))
                } catch {
                    Self.log.notice("refresh: notification wrap failed click=\(row.clickID, privacy: .public) gkv=\(gkv.versionID, privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
        }

        if entries.isEmpty, !activeRows.isEmpty {
            Self.log.notice(
                "refresh: zero cache entries for \(activeRows.count, privacy: .public) active click(s) — falling back to warmCacheForClick; path=\(NotifCache.pathFingerprint(), privacy: .public) exists=\(NotifCache.fileExistsOnDisk(), privacy: .public)"
            )
            for row in activeRows where row.streamingEnabled {
                _ = await Self.warmCacheForClick(
                    row.clickID,
                    clickNameCiphertextBase64: row.nameCiphertextBase64,
                    api: api,
                    crypto: crypto)
            }
            return
        }

        let writeOutcome = NotifCache.upsertWithOutcome(entries)
        let total = NotifCache.read().entries.count
        #if DEBUG
        let gkvSummary = entries.map { "\($0.clickID.uuidString)/\($0.groupKeyVersionID.uuidString)" }
            .joined(separator: ", ")
        Self.log.notice(
            "refresh: cached \(entries.count, privacy: .public) entry(ies) [\(gkvSummary, privacy: .public)]; write \(writeOutcome.ok ? "ok" : "FAILED", privacy: .public) \(writeOutcome.summary, privacy: .public); total=\(total, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
        )
        #else
        Self.log.notice(
            "refresh: cached \(entries.count, privacy: .public) click key(s); write \(writeOutcome.ok ? "ok" : "FAILED", privacy: .public) \(writeOutcome.summary, privacy: .public); total=\(total, privacy: .public) path=\(NotifCache.pathFingerprint(), privacy: .public)"
        )
        #endif
    }
}
