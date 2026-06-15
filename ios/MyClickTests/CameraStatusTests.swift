// MyClickTests/CameraStatusTests.swift
import XCTest
@testable import MyClick

/// Guards the PURE mode-discrimination rule for the heads-up status strip: which glyphs each surface
/// shows, and that the mic glyph reflects its STATE (both states yield a glyph, not just the
/// non-default one). The view itself is thin; this is where the behaviour Carl described is pinned.
final class CameraStatusTests: XCTestCase {

    func test_viewfinderShowsOnlyMicrophone() {
        XCTAssertEqual(CameraStatus.glyphs(for: .viewfinder, micEnabled: false).map(\.id), ["mic"])
        XCTAssertEqual(CameraStatus.glyphs(for: .viewfinder, micEnabled: true).map(\.id), ["mic"])
    }

    func test_bothMicStatesYieldAGlyph() {
        // The strip reflects STATE, not just the non-default state (Carl's correction): a glyph in
        // either state, so you can always see whether the mic is muted.
        XCTAssertEqual(CameraStatus.glyphs(for: .viewfinder, micEnabled: false).count, 1)
        XCTAssertEqual(CameraStatus.glyphs(for: .viewfinder, micEnabled: true).count, 1)
    }

    func test_micGlyphReflectsState() {
        let muted = StatusGlyph.microphone(enabled: false)
        let on = StatusGlyph.microphone(enabled: true)
        XCTAssertEqual(muted.systemName, "mic.slash.fill")
        XCTAssertFalse(muted.isAccent)
        XCTAssertEqual(on.systemName, "mic.fill")
        XCTAssertTrue(on.isAccent)
        // Stable id across states so SwiftUI animates the symbol in place rather than crossfading rows.
        XCTAssertEqual(muted.id, on.id)
    }
}
