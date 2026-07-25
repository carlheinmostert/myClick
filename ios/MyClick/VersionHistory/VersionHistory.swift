// MyClick/VersionHistory/VersionHistory.swift
import Foundation
import os

/// The dev-only "Coming in the next version" section, surfaced from the generated `PendingChanges`. Held as a
/// value type (rather than reading the statics directly in the view) so it is injectable in tests and so the
/// dev-flag / empty gating lives in one place.
struct PendingSection: Equatable {
    let sinceVersion: String
    let new: [String]
    let fixed: [String]

    var isEmpty: Bool { new.isEmpty && fixed.isEmpty }

    /// The live pending delta baked into the build by `generate-version-history.sh`.
    static var current: PendingSection {
        PendingSection(sinceVersion: PendingChanges.sinceVersion,
                       new: PendingChanges.new,
                       fixed: PendingChanges.fixed)
    }
}

/// What the first launch after an update should show. `.major` earns the forced "What's New" modal; `.minor`
/// gets the tappable toast.
enum Announcement: Equatable {
    case major(ReleaseEntry)
    case minor(ReleaseEntry)
}

/// Loads the committed release ledger from the bundle and answers the three questions the UI asks: what
/// shipped (`entries` / `latest`), what is coming next on an internal build (`pending`), and whether this
/// launch should announce a new version (`announcement`).
///
/// Fail-soft by construction: a missing or corrupt `releases.json` yields an empty `entries` (the screen
/// shows a graceful empty state) — logged once, never a crash. The pending card is gated on the developer
/// build flag (MYCLICK_DEVELOPER, which ships in Release per ADR-0047) AND a non-empty delta, so on a public
/// build it is present but only surfaces via the runtime-hidden Developer surface — not compiled out.
final class VersionHistory: ObservableObject {

    /// Shipped releases, newest first (sorted defensively regardless of file order).
    @Published private(set) var entries: [ReleaseEntry]

    private let isDeveloperBuild: Bool
    private let pendingSection: PendingSection

    private static let log = Logger(subsystem: "camera.myclick", category: "version-history")

    /// The compile-time developer flag, mirrored as a runtime value so the pending gate is testable both ways.
    static var compiledDeveloperFlag: Bool {
        #if MYCLICK_DEVELOPER
        return true
        #else
        return false
        #endif
    }

    /// Core designated initializer — takes the entries directly. Used by tests and by the bundle-loading
    /// convenience init below.
    init(entries: [ReleaseEntry],
         isDeveloperBuild: Bool = VersionHistory.compiledDeveloperFlag,
         pending: PendingSection = .current) {
        self.entries = entries.sorted(by: VersionHistory.newerFirst)
        self.isDeveloperBuild = isDeveloperBuild
        self.pendingSection = pending
    }

    /// The production initializer: loads the ledger from the bundle, fail-soft.
    convenience init(bundle: Bundle = Bundle(for: VersionHistory.self),
                     isDeveloperBuild: Bool = VersionHistory.compiledDeveloperFlag,
                     pending: PendingSection = .current) {
        self.init(entries: VersionHistory.loadEntries(from: bundle),
                  isDeveloperBuild: isDeveloperBuild,
                  pending: pending)
    }

    /// The newest shipped release, or nil when the ledger is empty/unreadable.
    var latest: ReleaseEntry? { entries.first }

    /// The "Coming next" section — nil unless this is a developer build AND the generated delta is non-empty.
    var pending: PendingSection? {
        guard isDeveloperBuild, !pendingSection.isEmpty else { return nil }
        return pendingSection
    }

    /// The launch-announce decision. Returns `.major`/`.minor` for the latest release when it has not yet been
    /// seen (`lastSeen != latest.version`), else nil. Because the comparison is on the MARKETING version, a
    /// build-number-only change (same version) never announces — the guard against nagging on every rebuild.
    func announcement(lastSeen: String?) -> Announcement? {
        guard let latest else { return nil }
        guard lastSeen != latest.version else { return nil }
        return latest.significance == .major ? .major(latest) : .minor(latest)
    }

    /// Whether the Settings row should show an unread dot: there is a latest release the user has not seen
    /// yet. Same criterion as `announcement` producing a result — a build-only change never lights the dot.
    func hasUnseenRelease(lastSeen: String?) -> Bool {
        announcement(lastSeen: lastSeen) != nil
    }

    // MARK: - Loading

    private static func loadEntries(from bundle: Bundle) -> [ReleaseEntry] {
        guard let url = bundle.url(forResource: "releases", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            log.error("releases.json missing from bundle — showing empty version history")
            return []
        }
        do {
            return try ReleaseLedger.decode(data).releases
        } catch {
            log.error("releases.json failed to decode — showing empty version history: \(String(describing: error), privacy: .public)")
            return []
        }
    }

    // MARK: - Defensive ordering

    /// Newest-first: compare the marketing version components numerically (so "0.10" > "0.9"), then break ties
    /// by build descending. Non-numeric components sort as 0 rather than trapping.
    static func newerFirst(_ a: ReleaseEntry, _ b: ReleaseEntry) -> Bool {
        let av = a.version.split(separator: ".").map { Int($0) ?? 0 }
        let bv = b.version.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0 ..< max(av.count, bv.count) {
            let x = i < av.count ? av[i] : 0
            let y = i < bv.count ? bv[i] : 0
            if x != y { return x > y }
        }
        return a.build > b.build
    }
}
