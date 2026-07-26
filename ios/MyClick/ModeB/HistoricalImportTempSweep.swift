// MyClick/ModeB/HistoricalImportTempSweep.swift
//
// The ONE-SHOT historical cleanup for Files-import cleartext copies that installs predating AN3/OCD60
// left stranded in an OS-created tmp subdirectory. Distinct from `LightTablePlaybackTemp` — which is the
// per-launch reaper for the app's OWN-prefixed temps in the tmp ROOT — because the files this sweep
// targets were never claimed into an owned namespace and do not sit in the root at all.

import Foundation
import os

/// A ONE-TIME, age-gated sweep of the cleartext Files-import copies that pre-AN3/OCD60 installs stranded
/// on disk. Runs once ever per install (a persisted stamp guards it), off the main thread, at launch.
///
/// **What these files are, and why the existing reaper does not reach them.** Before AN3/OCD60
/// (`c69939cc`), `FilesImportPicker`'s delegate read each `UIDocumentPickerViewController(asCopy: true)`
/// copy via `Data(contentsOf:)` and NEVER deleted it — so every Files import left a CLEARTEXT copy of a
/// picked original (potentially of unconsented children) on disk. `asCopy: true` does not hand the copy
/// back in the tmp ROOT: iOS stages it inside a per-invocation, SYSTEM-NAMED subdirectory of the app's
/// `tmp/` (historically `<tmp>/<UUID>/<original-name>` and/or an `Inbox`-style dir — the OS owns the
/// name and it varies by iOS version). AN3 fixed NEW imports by MOVING the delivered copy onto an owned
/// `myclick-modeb-import-` URL in the tmp root and deleting it eagerly; `LightTablePlaybackTemp`'s launch
/// reaper backstops that owned namespace. But that reaper enumerates only the tmp ROOT, non-recursively,
/// and matches only our own prefixes — so it can reach NEITHER the subdirectory NOR the system-named file
/// a pre-fix install stranded. This type is the dedicated backstop for exactly those historical strays.
///
/// **The landing directory IS now known — and this sweep stays a SUPERSET anyway. SETTLED; do not narrow.**
/// The landing subdirectory's name is undocumented, OS-created and iOS-version-dependent, so it could only
/// ever be observed, never derived. It was observed: a temporary DEBUG probe (AN8, the #942 follow-up)
/// recorded the parent directory of the delivered `asCopy: true` URLs on a real device on 2026-07-26 —
/// iPhone 12 mini, iOS 26.5, build 2208 — and answered `underTmp=true dir=<tmp>/camera.myclick.ios.dev-Inbox
/// count=3 exts=jpg`. So on CURRENT iOS the OS stages Files-picker copies in a bundle-id-named Inbox folder
/// under the app's `tmp`. The probe was deleted once it answered; this paragraph is its surviving result.
///
/// Knowing that, this sweep DELIBERATELY keeps the safe SUPERSET the AN3 brief authorises rather than
/// matching only `<bundle-id>-Inbox`: it descends into the app tmp's immediate SUBDIRECTORIES (never the
/// root — that is the existing reaper's domain and holds live system files) and, within each, reaps only
/// regular IMAGE files (the picker was `forOpeningContentTypes: [.image]`, so a stranded copy is always an
/// image) older than `historicalMinimumAge`. The reason is a mismatch of eras: the probe pins what TODAY's
/// iOS does on ONE device, whereas the strays this type exists to heal were written MONTHS ago by pre-AN3
/// installs running OLDER iOS, where the OS also used `<tmp>/<UUID>/<original-name>` (see the paragraph
/// above). Narrowing the match to the Inbox name would sail straight past a stray sitting in a UUID-named
/// dir — forfeiting real coverage of precisely the files this sweep is for — to buy a marginal blast-radius
/// reduction in a tree that is ALREADY triple-gated (subdirs only, image files only, age-gated) and
/// one-shot. That trade is not worth taking. This is a closed decision, not outstanding work: do not re-run
/// the analysis, and do not "helpfully" narrow the match to the Inbox directory.
///
/// **Why one-shot, not per-launch.** After AN3 no NEW file ever lands unclaimed in a tmp subdirectory, so
/// this cleanup is meaningful exactly once — the first launch after the update. Repeating it every launch
/// would re-scan the whole tmp subtree forever for no gain and needlessly widen the window in which the
/// superset heuristic could touch an unrelated framework's scratch. A persisted `UserDefaults` stamp makes
/// "once" durable across launches (contrast `LightTablePlaybackTemp`, whose per-process `Void` token
/// re-runs every launch because its owned namespaces keep accumulating orphans).
enum HistoricalImportTempSweep {
    private static let log = Logger(subsystem: "camera.myclick", category: "HistoricalImportTempSweep")

    /// The persisted one-shot stamp. Set once the sweep completes a pass (enumeration succeeded and a
    /// report was produced); a pass that could not even read the tmp root throws BEFORE this is set, so
    /// the catastrophic case retries next launch rather than silently giving up.
    static let hasRunDefaultsKey = "modeb.historicalImportTempSweep.hasRun.v1"

    /// A file must be at least this old before the sweep will touch it. The historical strays are days or
    /// weeks old, so this is generous headroom; its real job is the safety pin — at launch, before any
    /// picker exists this process, nothing in these subdirs is in-flight, and an hour guarantees the sweep
    /// can never race a Files import that a later launch somehow overlaps.
    static let historicalMinimumAge: TimeInterval = 3600

    /// The extensions a stranded Files-import copy can carry. The picker is `forOpeningContentTypes:
    /// [.image]` (`UTType.image`), so every historical copy is one of these; restricting to them keeps the
    /// superset sweep from considering any non-image scratch another framework may stage in a tmp subdir.
    /// Matched case-insensitively.
    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "tiff", "tif", "bmp", "webp",
        "dng", "raw", "cr2", "cr3", "nef", "arw", "rw2", "orf", "raf", "avif",
    ]

    // MARK: - Report

    /// What one sweep did. Returned rather than logged internally so a test can assert on it and the launch
    /// caller can log it loud. Filenames are the historical ORIGINAL names (potentially identifying), so the
    /// caller logs individual names redactably and only counts in the clear — see `sweepAtLaunch`.
    struct SweepReport: Equatable {
        /// Files removed.
        var reaped: [String] = []
        /// Matched (image, in a subdir) but too young to touch (see `historicalMinimumAge`).
        var spared: Int = 0
        /// Matched, but neither a creation nor a modification date could be read, so age is UNKNOWN.
        /// Left on disk — we never delete a file we cannot judge — and reported, not swallowed.
        var unreadable: [String] = []
        /// A tmp subdirectory that could not be enumerated. Reported, pass continues.
        var unreadableDirs: [String] = []
        /// Matched and old enough, but the removal itself failed.
        var failed: [String] = []
        /// How many tmp subdirectories were descended into (diagnostic).
        var subdirsScanned: Int = 0

        var isQuiet: Bool {
            reaped.isEmpty && unreadable.isEmpty && unreadableDirs.isEmpty && failed.isEmpty
        }

        var summary: String {
            "reaped=\(reaped.count) spared=\(spared) unreadable=\(unreadable.count) "
                + "unreadableDirs=\(unreadableDirs.count) failed=\(failed.count) subdirsScanned=\(subdirsScanned)"
        }
    }

    // MARK: - Sweep

    /// Whether `url` names a regular-file image by extension (case-insensitive). The extension gate is what
    /// keeps the superset sweep off non-image framework scratch that may share a tmp subdir.
    static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// Reap stranded historical Files-import copies from the app tmp's immediate subdirectories.
    ///
    /// Descends ONLY into immediate subdirectories of `tmpRoot` — never the root itself (that is
    /// `LightTablePlaybackTemp`'s domain and holds live system/framework files) — and within each removes
    /// regular image files older than `minimumAge`. Fails loud: a `tmpRoot` that cannot be enumerated is
    /// THROWN (the backstop is not running and that must be visible, not assumed); a single subdirectory or
    /// file that misbehaves is collected into the report rather than aborting the pass.
    static func sweepHistoricalImportTemps(underTmp tmpRoot: URL,
                                           olderThan minimumAge: TimeInterval = historicalMinimumAge,
                                           now: Date = Date()) throws -> SweepReport {
        let manager = FileManager.default
        let children = try manager.contentsOfDirectory(at: tmpRoot,
                                                       includingPropertiesForKeys: [.isDirectoryKey],
                                                       options: [.skipsHiddenFiles])
        let cutoff = now.addingTimeInterval(-max(0, minimumAge))
        let fileKeys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey, .contentModificationDateKey]
        var report = SweepReport()

        for child in children {
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }   // root-level files belong to the existing reaper, not this one
            report.subdirsScanned += 1

            let files: [URL]
            do {
                files = try manager.contentsOfDirectory(at: child,
                                                        includingPropertiesForKeys: fileKeys,
                                                        options: [.skipsHiddenFiles])
            } catch {
                // Fail loud, don't abort the whole pass for one unreadable subdir.
                report.unreadableDirs.append(child.lastPathComponent)
                continue
            }

            for url in files {
                guard isImageFile(url) else { continue }
                let isRegular = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isRegular else { continue }
                let name = url.lastPathComponent
                guard let stamp = newestTimestamp(of: url, keys: fileKeys) else {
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
        }
        return report
    }

    /// Newer of creation / modification date; nil only when NEITHER can be read — the one case the sweep
    /// refuses to act on (an unjudgeable file is left on disk). Conservative direction: anything that looks
    /// fresh by EITHER measure is spared.
    private static func newestTimestamp(of url: URL, keys: [URLResourceKey]) -> Date? {
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
        let dates = [values.creationDate, values.contentModificationDate].compactMap { $0 }
        return dates.max()
    }

    // MARK: - One-shot orchestration

    /// Run the sweep unless the persisted one-shot stamp has already fired. Returns the report if it ran,
    /// or nil if the stamp blocked it. Synchronous and fully injectable, so the one-shot guard, the sweep,
    /// and the stamp-set are all unit-testable without touching real launch or the shared tmp root.
    ///
    /// The stamp is set only AFTER a pass completes (a report exists). A pass that cannot read the tmp root
    /// throws out of `sweepHistoricalImportTemps` before the stamp is set, so that catastrophic case retries
    /// on the next launch. Per-file / per-subdir trouble does NOT block the stamp — it is surfaced in the
    /// report (and logged loud by `sweepAtLaunch`), and re-running an idempotent delete would not help.
    @discardableResult
    static func runOnceIfNeeded(defaults: UserDefaults,
                                tmpRoot: URL,
                                olderThan minimumAge: TimeInterval = historicalMinimumAge,
                                now: Date = Date()) throws -> SweepReport? {
        guard !defaults.bool(forKey: hasRunDefaultsKey) else { return nil }
        let report = try sweepHistoricalImportTemps(underTmp: tmpRoot, olderThan: minimumAge, now: now)
        defaults.set(true, forKey: hasRunDefaultsKey)
        return report
    }

    /// Run the one-shot sweep once for this install, off the main thread so launch is never stalled by tmp
    /// I/O. Called from `AppDelegate.application(_:didFinishLaunchingWithOptions:)` right after the
    /// per-launch owned-temp reaper.
    ///
    /// Logging is filenames-only by house decision (never file contents — these are stranded cleartext of
    /// children's photos), but the historical filenames are the ORIGINAL user names and may themselves be
    /// identifying. So individual names are logged REDACTABLY (`.private` — visible under a debugger or a
    /// direct device log read, redacted in release) and only aggregate COUNTS go out in the clear.
    static func sweepAtLaunch(defaults: UserDefaults = .standard,
                              tmpRoot: URL = FileManager.default.temporaryDirectory) {
        guard !defaults.bool(forKey: hasRunDefaultsKey) else { return }
        Task.detached(priority: .utility) {
            do {
                guard let report = try runOnceIfNeeded(defaults: defaults, tmpRoot: tmpRoot) else { return }
                // Quiet is the normal case (nothing stranded) and stays silent; anything else is said loud.
                if !report.isQuiet {
                    log.notice("historical Files-import sweep: \(report.summary, privacy: .public)")
                    for name in report.reaped {
                        log.notice("historical Files-import sweep reaped: \(name, privacy: .private)")
                    }
                    for name in report.unreadable {
                        log.error("historical Files-import sweep could not read the age of \(name, privacy: .private) — left on disk")
                    }
                    for name in report.unreadableDirs {
                        log.error("historical Files-import sweep could not read subdir \(name, privacy: .private)")
                    }
                    for entry in report.failed {
                        log.error("historical Files-import sweep could not remove \(entry, privacy: .private)")
                    }
                }
            } catch {
                // No silent fallback: if the tmp root cannot be read the backstop is NOT running, and the
                // one-shot stamp is deliberately left unset so the next launch retries.
                log.error("historical Files-import sweep FAILED to read the temp directory: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
