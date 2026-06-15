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

    func test_lightTableShowsMuteManualObscureAndMarkers() {
        // Carl's spec: the Light Table reflects mute + the tool pill's Manual obscure + Markers.
        let ids = CameraStatus.glyphs(for: .lightTable, micEnabled: false,
                                      manualObscureOn: true, markersOn: false).map(\.id)
        XCTAssertEqual(ids, ["mic", "manualObscure", "markers"])
    }

    func test_toolPillGlyphsReflectState() {
        // Item 7/8: colour-free, one source of truth. State reads STRUCTURALLY — the FILLED symbol (on)
        // vs the OUTLINE symbol (off), plus the `on` flag — never a hue, and with no per-toggle "attention"
        // exception (the old `isAccent` highlight is gone). The same one rule for every toggle.
        XCTAssertEqual(StatusGlyph.manualObscure(on: false).systemName, "hand.draw")
        XCTAssertEqual(StatusGlyph.manualObscure(on: true).systemName, "hand.draw.fill")
        XCTAssertTrue(StatusGlyph.manualObscure(on: true).on)
        XCTAssertFalse(StatusGlyph.manualObscure(on: false).on)
        // Markers standardised on the dashed-rectangle footprint (retiring the card's old viewfinder glyph),
        // following the same on -> filled / off -> outline rule.
        XCTAssertEqual(StatusGlyph.markers(on: true).systemName, "rectangle.dashed")
        XCTAssertEqual(StatusGlyph.markers(on: false).systemName, "rectangle.slash")
        XCTAssertTrue(StatusGlyph.markers(on: true).on)
        XCTAssertFalse(StatusGlyph.markers(on: false).on)
        // Stable ids across states so the strip animates each symbol in place.
        XCTAssertEqual(StatusGlyph.manualObscure(on: false).id, StatusGlyph.manualObscure(on: true).id)
        XCTAssertEqual(StatusGlyph.markers(on: false).id, StatusGlyph.markers(on: true).id)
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
        XCTAssertFalse(muted.on)
        XCTAssertEqual(on.systemName, "mic.fill")
        XCTAssertTrue(on.on)
        // Stable id across states so SwiftUI animates the symbol in place rather than crossfading rows.
        XCTAssertEqual(muted.id, on.id)
    }
}
