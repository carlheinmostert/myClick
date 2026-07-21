// MyClick/Review/LightTable/LightTablePlaybackTemp.swift
//
// The one namespace for the Light Table's decrypted-playback temp files, and the app's ONE launch
// reaper for every owned temp namespace — these playback temps and Mode B's claimed Files-picker
// copies (`ModeBImportTemp`, minted and eagerly deleted over there; swept here).

import Foundation
import os

/// Mints — and sweeps — the temp files the Light Table writes when it decrypts an OBSCURED render
/// movie for playback. The SWEEP additionally covers every other owned temp namespace
/// (`sweptPrefixes` — today that adds Mode B's claimed Files-picker copies), so the app keeps ONE
/// reaper; the minting doctrine documented here is the playback temps' own.
///
/// **What these files are.** `EncryptedPocketStore.decryptRenderVideo` returns the OBSCURED RENDER
/// MOVIE: the processed output, faces already resolved. It is NOT a cleartext original, so nothing
/// here touches the "no recoverable cleartext original ever persists" guarantee (ADR-0005). What it
/// IS, is plaintext-on-disk of recognised faces, written into `temporaryDirectory` with
/// `NSFileProtectionComplete` + backup exclusion — and, until this type existed, with nothing in the
/// app reaping it. Disk hygiene and posture; no more than that.
///
/// **Why every path is unique.** Every one of these used to be DETERMINISTIC — one path per frame,
/// e.g. `play-<frame id>.mov` — so every decrypt of a frame resolved to the same file. That is a
/// collision, and it has bitten twice:
///
///   - OCD3: several `syncStripEmbeddedVideo()` triggers fire in one beat when the Light Table opens,
///     each starting its own decrypt onto the one path; the next `load` deleted the very file it was
///     about to play, and the band's play/pause + scrubber sat dead until the user paged away and back.
///   - The loupe: the film-strip controller and the loupe controller decrypt the SAME frame
///     independently. Closing the loupe tore down its surface and unlinked the shared path out from
///     under the strip's live player — the same dead transport, a different trigger.
///
/// A fresh path per decrypt removes the collision at its root: two readers of one frame simply hold
/// two files, and each owns the deletion of its own. The alternative — serialising the two
/// controllers on one shared path — was considered and rejected.
///
/// **Why the sweep is not optional.** Unique paths mean nothing coalesces them any more, so a crash
/// or a force-quit between `load` and `tearDown` strands a decrypted movie in `temporaryDirectory`
/// with no owner left to delete it. Eager deletion by the holder stays the PRIMARY mechanism
/// (`EmbeddedRenderMovieController.tearDown`, the caller-side `removeItem` when a decrypt lands too
/// late to be used); `sweepAtLaunch` is the backstop for the paths where no `defer` ever runs.
enum LightTablePlaybackTemp {
    private static let log = Logger(subsystem: "camera.myclick", category: "LightTablePlaybackTemp")

    /// What a given temp exists for. Carried in the filename purely so an orphan is legible in a
    /// sweep log — nothing branches on it.
    enum Purpose: String {
        /// The in-place render-movie player (film-strip aperture + loupe, and the Live key-photo scrubber).
        case play
        /// `AVAssetImageGenerator` source for the key-photo still extraction.
        case keyStill = "key-still"
        /// The `PHLivePhoto` preview pair handed to the aperture (still + movie).
        case livePair = "live-pair"
        /// The un-paired source movie the Live pairing reads and discards.
        case livePairSource = "live-pair-source"
    }

    /// The prefix that makes a file one THIS type minted. Deliberately distinctive: `temporaryDirectory`
    /// is shared with system and framework machinery, and the sweep must never blindly empty it.
    static let filenamePrefix = "myclick-lt-playback-"

    /// Every owned prefix the launch sweep reaps (AN3/OCD60). This type stays the ONE reaper: the
    /// playback temps minted above, plus Mode B's claimed Files-picker copies — CLEARTEXT picked
    /// originals whose primary deletion is the picker batch's own eager delete + cleanup
    /// (`ModeBImportTemp`); the sweep is their crash/force-quit backstop exactly as it is for
    /// playback temps. Each prefix is distinctive for the same shared-directory reason as
    /// `filenamePrefix`.
    static let sweptPrefixes: [String] = [filenamePrefix, ModeBImportTemp.filenamePrefix]

    /// A matching file must be at least this old before the sweep will touch it. See `sweepOrphans`
    /// for why this — combined with sweeping only at launch — makes reaping a live file impossible.
    static let minimumOrphanAge: TimeInterval = 60

    /// Mint a FRESH, never-before-used temp URL. Two calls never collide, including for the same frame:
    /// that is the whole point (see the type doc). `frameID` rides along for diagnosis only — the
    /// controller publishes `lastPathComponent` as `loadedAssetIdentity`, so a log names the frame.
    static func url(for purpose: Purpose,
                    frameID: UUID,
                    pathExtension: String,
                    in directory: URL = FileManager.default.temporaryDirectory) -> URL {
        let name = "\(filenamePrefix)\(purpose.rawValue)-\(frameID.uuidString)-\(UUID().uuidString).\(pathExtension)"
        return directory.appendingPathComponent(name)
    }

    /// Whether `name` is a file one of OUR owned namespaces minted (`sweptPrefixes`). The sweep's entire
    /// matching rule — anything else in `temporaryDirectory` belongs to someone else and is left
    /// strictly alone.
    static func isOurs(_ name: String) -> Bool {
        sweptPrefixes.contains { name.hasPrefix($0) }
    }

    // MARK: - Sweep

    /// What one sweep did. Returned rather than logged internally so a test can assert on it and the
    /// launch caller can log it loud.
    struct SweepReport: Equatable {
        /// Files removed.
        var reaped: [String] = []
        /// Ours, but too young to touch (see `minimumOrphanAge`).
        var spared: Int = 0
        /// Ours, but neither a creation nor a modification date could be read, so their age is UNKNOWN.
        /// Deliberately left on disk — we never delete a file we cannot judge — and reported, not swallowed.
        var unreadable: [String] = []
        /// Ours and old enough, but the removal itself failed.
        var failed: [String] = []

        var isQuiet: Bool { reaped.isEmpty && unreadable.isEmpty && failed.isEmpty }

        var summary: String {
            "reaped=\(reaped.count) spared=\(spared) unreadable=\(unreadable.count) failed=\(failed.count)"
        }
    }

    /// Remove orphaned temps from OUR owned namespaces (playback temps + Mode B picker copies).
    ///
    /// **It cannot reap a live file.** Two independent guards, per the brief, because a sweep racing a
    /// live playback session would recreate the very bug this branch fixes:
    ///
    ///   1. It runs ONCE, dispatched at process launch (`sweepAtLaunch`), long before any Light Table
    ///      surface or Mode B picker — and therefore any mint in either namespace — can exist.
    ///   2. It only considers files whose newest timestamp is older than `minimumAge` (60s by default).
    ///      So even if (1) were ever weakened, a file this process minted would have to be a minute old
    ///      within milliseconds of launch to qualify. It cannot be.
    ///
    /// The age uses the NEWER of creation and modification date, which is the conservative direction:
    /// anything that looks fresh by EITHER measure is spared.
    ///
    /// Fails loud. A `temporaryDirectory` we cannot enumerate is thrown, not swallowed — per-file
    /// trouble is collected into the report rather than aborting the pass.
    @discardableResult
    static func sweepOrphans(in directory: URL = FileManager.default.temporaryDirectory,
                             olderThan minimumAge: TimeInterval = minimumOrphanAge,
                             now: Date = Date()) throws -> SweepReport {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey]
        let entries = try manager.contentsOfDirectory(at: directory,
                                                      includingPropertiesForKeys: keys,
                                                      options: [.skipsHiddenFiles])
        let cutoff = now.addingTimeInterval(-max(0, minimumAge))
        var report = SweepReport()
        for url in entries {
            let name = url.lastPathComponent
            guard isOurs(name) else { continue }
            guard let stamp = newestTimestamp(of: url, keys: keys) else {
                report.unreadable.append(name)
                continue
            }
            guard stamp < cutoff else {
                report.spared += 1
                continue
            }
            do {
                try manager.removeItem(at: url)
                report.reaped.append(name)
            } catch {
                report.failed.append("\(name): \(error.localizedDescription)")
            }
        }
        return report
    }

    /// Newer of creation / modification date; nil only when NEITHER can be read, which is the one case
    /// the sweep refuses to act on.
    private static func newestTimestamp(of url: URL, keys: [URLResourceKey]) -> Date? {
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
        let dates = [values.creationDate, values.contentModificationDate].compactMap { $0 }
        return dates.max()
    }

    /// Run the sweep once for this process, off the main thread so launch is never stalled by tmp I/O.
    ///
    /// Called from `AppDelegate.application(_:didFinishLaunchingWithOptions:)` — the earliest app-owned
    /// point, and one that runs exactly once. The `Void` static below is what makes "once" structural:
    /// Swift initialises a static lazily and exactly once, so repeat calls are free no-ops without any
    /// hand-rolled flag or lock.
    static func sweepAtLaunch() {
        _ = launchSweepToken
    }

    private static let launchSweepToken: Void = {
        Task.detached(priority: .utility) {
            do {
                let report = try sweepOrphans()
                // Quiet is the normal case (nothing orphaned) and stays silent; anything else is said out loud.
                if !report.isQuiet {
                    log.notice("launch sweep: \(report.summary, privacy: .public)")
                    for entry in report.failed {
                        log.error("launch sweep could not remove an orphan: \(entry, privacy: .public)")
                    }
                    for entry in report.unreadable {
                        log.error("launch sweep could not read the age of \(entry, privacy: .public) — left on disk")
                    }
                }
            } catch {
                // No silent fallback: if the temp directory cannot be read, the backstop is NOT running
                // and that must be visible rather than assumed.
                log.error("launch sweep FAILED to read the temp directory: \(error.localizedDescription, privacy: .public)")
            }
        }
    }()
}
