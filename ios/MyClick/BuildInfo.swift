// BOOTSTRAP DEFAULT — generated from BuildInfo.swift.template, tracked on purpose.
//
// This file MUST exist on a clean clone so the first compile can find BuildInfo
// before the pre-build script runs. ios/scripts/generate-build-info.sh overwrites it
// on every build with the real git commit count (`git rev-list --count HEAD`), so the
// number it stamps stays in lock-step with CURRENT_PROJECT_VERSION (CFBundleVersion).
// The committed value here is a safe bootstrap default; do not hand-edit it — edit
// BuildInfo.swift.template instead. A real build overwrites it (write-only-on-change).

import Foundation

enum BuildInfo {
    /// Auto-derived from the git commit count at build time so the running build is
    /// confirmable on-screen without anyone hand-bumping a constant.
    static let number = 1
    static var label: String { "build \(number)" }
}
