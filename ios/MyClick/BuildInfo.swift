// GENERATED FILE — do not edit, do not commit.
//
// Produced from BuildInfo.swift.template by ios/scripts/generate-build-info.sh, which
// runs as XcodeGen's `preGenCommand` on every `xcodegen generate` and again as a
// pre-build script phase (see ios/project.yml). The number is the git commit count
// (`git rev-list --count HEAD`), so it can never be hand-forgotten.
//
// This number and CURRENT_PROJECT_VERSION (CFBundleVersion) agree in the built bundle
// because the stamp happens at GENERATE time, before xcodebuild resolves the xcconfig.
// Writing both from one source is necessary but is not sufficient on its own: while the
// stamp ran only as a pre-build phase, Xcode had already fixed CFBundleVersion from the
// previous on-disk value, so the bundle and this number disagreed even though a single
// script wrote both. Edit the template, never the generated file.

import Foundation

enum BuildInfo {
    /// Auto-derived from the git commit count at build time so the running build is
    /// confirmable on-screen without anyone hand-bumping a constant.
    static let number = 2108
    static var label: String { "build \(number)" }
}
