import Foundation
import os

/// Per-Click Live Activity quiet-end DEADLINES, in the App Group (ADR-0029).
///
/// WHY THIS FILE EXISTS AT ALL (A73). The quiet gap that winds a tile down used to be an in-process
/// `Task.sleep` and nothing else. That task dies with the process, and dying with the process is the NORMAL
/// outcome here rather than an edge case: the whole shape of a Stream poke is "the phone buzzes, the user
/// looks, the phone goes back in the pocket", so iOS suspends and then terminates the app long before fifteen
/// minutes are up. The tile it was supposed to retire then had nothing left alive to retire it.
///
/// A DEADLINE IS DURABLE IN A WAY A TIMER IS NOT. Writing down the moment the gap runs out — rather than
/// counting down to it — means the next launch can ask a question the timer could not survive to answer: has
/// this tile already outlived its gap? The old resume path could not ask it, so it did the only thing it
/// could and started a FRESH fifteen minutes on every adopt, which made a relaunch extend the stale tile
/// rather than clear it.
///
/// Deadlines are not sensitive. A wall-clock instant paired with a Click id says nothing a stranger holding
/// the phone could not read off the tile itself, so this carries the same protection class as its two
/// siblings (`LiveActivityClickNameCache`, `LiveActivityRecentBlobCache`) and no more.
public struct LiveActivityQuietEndFile: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    /// Lowercase Click UUID string → quiet-end deadline, as seconds since 1970.
    ///
    /// STORED AS A `Double`, not a `Date`, deliberately: `Date`'s `Codable` representation is seconds since
    /// the 2001 reference date, which is correct but reads as an unexplained offset in a file a human may
    /// have to look at during a lock-screen investigation. An epoch stamp is the one every other tool agrees
    /// on.
    public var deadlinesByClick: [String: Double]

    public init(schemaVersion: Int = 1, deadlinesByClick: [String: Double] = [:]) {
        self.schemaVersion = schemaVersion
        self.deadlinesByClick = deadlinesByClick
    }

    // MARK: - Pure operations on the value
    //
    // The mutations live HERE rather than on the cache enum so they are checkable without an App Group
    // container — which a unit-test host does not have, and which would otherwise make every one of these
    // rules only observable on a device.

    /// This Click's deadline, or nil when none was ever written (or it was cleared with the tile).
    public func deadline(for clickID: UUID) -> Date? {
        guard let epoch = deadlinesByClick[Self.key(clickID)] else { return nil }
        return Date(timeIntervalSince1970: epoch)
    }

    /// Write or overwrite this Click's deadline. Overwrite is the common case, not the exception: every fresh
    /// poke pushes the gap out again.
    public mutating func setDeadline(_ deadline: Date, for clickID: UUID) {
        deadlinesByClick[Self.key(clickID)] = deadline.timeIntervalSince1970
    }

    /// Forget this Click's deadline. Called when the tile ends, so a deadline can never outlive the tile it
    /// describes and be read back against some later, unrelated tile for the same Click.
    public mutating func removeDeadline(for clickID: UUID) {
        deadlinesByClick.removeValue(forKey: Self.key(clickID))
    }

    /// Drop every deadline that does not belong to one of `clickIDs` — the Clicks that still have a live tile.
    ///
    /// Without this the file only ever grows: a tile ended by the SYSTEM (its lifetime cap) or dismissed by the
    /// user is never routed through `endActivity`, so its deadline is never removed by the path above. Pruning
    /// against the set of activities ActivityKit actually reports is the only way those entries leave.
    public mutating func retain(only clickIDs: Set<UUID>) {
        let live = Set(clickIDs.map(Self.key))
        deadlinesByClick = deadlinesByClick.filter { live.contains($0.key) }
    }

    private static func key(_ clickID: UUID) -> String { clickID.uuidString.lowercased() }
}

public enum LiveActivityQuietEndCache {
    /// A73 (repair) — THIS FILE FAILS LOUD.
    ///
    /// Every mutation here returns a `Bool` and every caller discards it, which is house style across all three
    /// Live Activity caches. That is defensible for the callers — there is nothing useful a poke handler can do
    /// about a failed App Group write — but it was NOT defensible for this file to say nothing at all, because
    /// the failures are not equivalent:
    ///
    ///   * A failed `setDeadline` costs the next launch one extra gap. Recoverable.
    ///   * A failed `remove` leaves a deadline outliving the tile it describes — and that stored instant is then
    ///     read back against a LATER tile for the same Click and retires it on sight. That is precisely the
    ///     failure A73 exists to close, silently reopened.
    ///   * A file that EXISTS but will not decode reads as "nothing was ever recorded", which restores the old
    ///     always-a-fresh-gap behaviour: the tile is never retired and nothing anywhere says why.
    ///
    /// Under this project's no-silent-fallbacks rule a load-bearing write that fails has to say so. There is no
    /// user surface for any of this — the honest loud is the log.
    private static let log = Logger(subsystem: "notifications.myclick", category: "live-activity-quiet-end")

    private static let writeProtection: Data.WritingOptions = [
        .atomic,
        .completeFileProtectionUntilFirstUserAuthentication,
    ]

    public static func fileURL() -> URL? {
        NotifCache.appGroupContainerURL()?
            .appendingPathComponent(NotifIdentifiers.liveActivityQuietEndFileName)
    }

    public static func read() -> LiveActivityQuietEndFile {
        guard let url = fileURL(), FileManager.default.fileExists(atPath: url.path) else {
            // No file yet is the ordinary state on a fresh install and the first run after an update. Silent.
            return LiveActivityQuietEndFile()
        }
        guard let data = try? Data(contentsOf: url) else {
            // A file that exists and cannot be READ is a real fault — most likely file protection while the
            // device is locked, which is exactly when a poke arrives. Reading it as "nothing recorded" hands
            // every tile a fresh gap and retires none of them, in silence.
            log.error("quiet-end cache exists but could not be read — every tile will be given a fresh gap and none will be retired early")
            return LiveActivityQuietEndFile()
        }
        guard let file = try? JSONDecoder().decode(LiveActivityQuietEndFile.self, from: data) else {
            log.error("quiet-end cache could not be decoded (\(data.count, privacy: .public) bytes) — it reads as 'nothing was ever recorded', which restores the always-a-fresh-gap behaviour A73 removed")
            return LiveActivityQuietEndFile()
        }
        return file
    }

    /// The stored deadline for one Click, or nil when none is recorded.
    public static func deadline(for clickID: UUID) -> Date? {
        read().deadline(for: clickID)
    }

    @discardableResult
    public static func setDeadline(_ deadline: Date, for clickID: UUID) -> Bool {
        var file = read()
        file.setDeadline(deadline, for: clickID)
        return write(file, operation: "set the quiet-end deadline — the next launch will give this tile a fresh gap instead of reconciling it")
    }

    @discardableResult
    public static func remove(clickID: UUID) -> Bool {
        var file = read()
        guard file.deadline(for: clickID) != nil else { return true }
        file.removeDeadline(for: clickID)
        // THE WORST OF THE THREE. A deadline left behind when its tile ends is read back against the NEXT tile
        // for the same Click and retires it on sight — the bug A73 was written to close.
        return write(file, operation: "clear the quiet-end deadline of a tile that has ended — it can now retire a LATER tile for the same Click on sight")
    }

    /// Prune to the Clicks that still have a live tile. See `LiveActivityQuietEndFile.retain(only:)`.
    @discardableResult
    public static func retain(only clickIDs: Set<UUID>) -> Bool {
        var file = read()
        let before = file.deadlinesByClick
        file.retain(only: clickIDs)
        guard file.deadlinesByClick != before else { return true }
        return write(file, operation: "prune quiet-end deadlines for tiles that no longer exist")
    }

    /// `operation` names, in the caller's terms, what is now NOT true — so a device log says which of the three
    /// failures happened and what it costs, rather than "write failed".
    @discardableResult
    private static func write(_ file: LiveActivityQuietEndFile, operation: String) -> Bool {
        guard let url = fileURL() else {
            log.error("could not \(operation, privacy: .public): no App Group container")
            return false
        }
        guard let data = try? JSONEncoder().encode(file) else {
            log.error("could not \(operation, privacy: .public): the file would not encode")
            return false
        }
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: writeProtection)
            return true
        } catch {
            log.error("could not \(operation, privacy: .public): \(String(describing: error), privacy: .public)")
            return false
        }
    }
}
