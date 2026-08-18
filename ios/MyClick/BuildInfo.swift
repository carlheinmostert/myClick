// GENERATED FILE — do not edit, do not commit.
//
// Produced from BuildInfo.swift.template by ios/scripts/generate-build-info.sh,
// which runs as an XcodeGen pre-build script phase (see ios/project.yml) and also
// once before `xcodegen generate`. The number is the git commit count
// (`git rev-list --count HEAD`), so it can never be hand-forgotten or drift out of
// sync with CURRENT_PROJECT_VERSION (CFBundleVersion) — both are stamped from the
// same source. Edit the template, never this file.

import Foundation

enum BuildInfo {
    /// Auto-derived from the git commit count at build time so the running build is
    /// confirmable on-screen without anyone hand-bumping a constant.
    static let number = 1116
    static var label: String { "build \(number)" }
}
