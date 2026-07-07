// MyClick/VersionHistory/ReleaseEntry.swift
import Foundation

/// How prominently a release announces itself on the first launch after an update. `.major` earns the
/// traditional forced "What's New" modal (dismiss once); `.minor` gets a tappable toast. Set by Carl at the
/// release-approval gate (PR2), auto-suggested from the version bump.
///
/// Decodes forward-compatibly: an unknown value from a future ledger (written by a newer app that this build
/// doesn't understand) falls back to `.minor` — the quieter choice — rather than throwing, so an old build
/// never crashes on a new ledger.
enum Significance: String, Codable {
    case major
    case minor

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Significance(rawValue: raw) ?? .minor
    }
}

/// The distribution channel a release shipped on. Drives the small channel label on the timeline and
/// future-proofs the ledger. Like `Significance`, an unknown value decodes to a safe default (`.testflight`,
/// the neutral middle) instead of throwing.
enum Channel: String, Codable {
    case closedBeta = "closed-beta"
    case testflight
    case appstore

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Channel(rawValue: raw) ?? .testflight
    }

    /// The user-facing label for the channel line on the timeline.
    var label: String {
        switch self {
        case .closedBeta: return "Closed beta"
        case .testflight: return "TestFlight"
        case .appstore: return "App Store"
        }
    }
}

/// One shipped release in the durable ledger. This is BOTH the record of what shipped AND the exact copy the
/// app renders — `new`/`fixed` are the only text the screen ever shows (sanitized, founder-voice, approved at
/// the release gate). Identified by `version`, which is unique and monotonic for public releases.
struct ReleaseEntry: Codable, Identifiable, Equatable {
    /// The marketing version — the user-facing heading (e.g. "0.1", "0.3", "1.0").
    let version: String
    /// The git commit count at release; quiet secondary data, ties into the To-test build-N discipline.
    let build: Int
    /// ISO date string (yyyy-MM-dd) the release shipped. Kept as a string: it is display copy, not a Date the
    /// app computes on, so there is no timezone parsing to get wrong.
    let date: String
    /// The release SHA the pending delta is measured against (`git log <sha>..HEAD`). Optional so an older
    /// seed without a recorded boundary still decodes; the generator falls back to a commit-count walk.
    let sha: String?
    let channel: Channel
    let significance: Significance
    /// Optional one-line for the major modal; absent for minor releases.
    let headline: String?
    /// The sanitized, founder-voice "New" bullets.
    let new: [String]
    /// The sanitized, founder-voice "Fixed" bullets.
    let fixed: [String]

    var id: String { version }
}

/// The top-level shape of `releases.json`: a schema version plus the releases array (newest first by
/// convention; the service also sorts defensively). Decoded at runtime from the bundled resource.
struct ReleaseLedger: Codable, Equatable {
    let schemaVersion: Int
    let releases: [ReleaseEntry]

    /// Decode a ledger from raw JSON. THROWS a catchable `DecodingError` on a malformed blob rather than
    /// trapping — callers fail soft to an empty state. Unknown enum values do NOT throw (they fall back; see
    /// `Significance` / `Channel`), so only genuinely broken JSON reaches the `throws`.
    static func decode(_ data: Data) throws -> ReleaseLedger {
        try JSONDecoder().decode(ReleaseLedger.self, from: data)
    }
}
