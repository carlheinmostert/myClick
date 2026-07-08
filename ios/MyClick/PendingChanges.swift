// GENERATED FILE — do not edit, do not commit changes.
//
// Produced from PendingChanges.swift.template by ios/scripts/generate-version-history.sh,
// which runs as an XcodeGen pre-build script phase (see ios/project.yml) and also once
// before `xcodegen generate`. It mechanically summarises the unreleased feat/fix commits
// since the latest ledger entry in releases.json — offline, no network, no AI — the same
// proven pattern as BuildInfo.swift. The filter (feat/fix only, a security denylist, the
// Skip-Changelog / User-Note trailers) is the sanitization guarantee. Edit the template,
// never this file. The pending card is rendered ONLY under the MYCLICK_DEVELOPER build
// flag; a public App Store build never shows it.

import Foundation

enum PendingChanges {
    /// The latest ledger version this delta is measured against.
    static let sinceVersion = "0.1"
    /// The latest ledger build this delta is measured against.
    static let sinceBuild = 355
    /// Sanitized, mechanically-derived "New" lines (feat commits since the boundary).
    static let new: [String] = []
    /// Sanitized, mechanically-derived "Fixed" lines (fix commits since the boundary).
    static let fixed: [String] = []
    /// True when there is nothing pending — the "Coming next" card is hidden.
    static var isEmpty: Bool { new.isEmpty && fixed.isEmpty }
}
