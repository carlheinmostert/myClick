import XCTest
@testable import MyClick

/// Pins the 1-up provenance info pill: content is built from the media's OWN stamp, resolves Click ids to
/// names + the photographer email locally, reuses the Light Table band's line-builder verbatim (no drift),
/// and the collapsed/expanded state shows the right lines.
final class ProvenanceInfoPillTests: XCTestCase {

    private let clickA = UUID()
    private let clickB = UUID()

    /// A representative developed-capture stamp: two contributing Clicks, a kept/obscured/removed split, a
    /// concrete style, a photographer email, and an app-version string.
    private func stamp(mode: ProvenanceStamp.Mode = .capture,
                       style: String = "mosaic.hex",
                       clicks: [UUID]? = nil,
                       kept: Int = 3, obscured: Int = 2, removed: Int = 1,
                       photographer: String? = " line@greenfield.test") -> ProvenanceStamp {
        ProvenanceStamp(
            mode: mode,
            style: style,
            clickIDs: clicks ?? [clickA, clickB],
            kept: kept, obscured: obscured,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            appVersion: "734 · staging",
            removed: removed,
            photographerEmail: photographer)
    }

    private func names(_ id: UUID) -> String? {
        switch id {
        case clickA: return "Greenfield 3B"
        case clickB: return "Swim Squad"
        default: return nil
        }
    }

    // MARK: Headline (the accountability line)

    func test_content_headline_isTakenByPhotographerEmail() {
        let content = ProvenanceInfoContent(stamp: stamp(), clickName: names)
        XCTAssertEqual(content.takenBy, "Taken by line@greenfield.test")
        // The headline leads the expanded card.
        XCTAssertEqual(content.allLines.first, "Taken by line@greenfield.test")
    }

    func test_content_noPhotographer_omitsHeadline() {
        let content = ProvenanceInfoContent(stamp: stamp(photographer: nil), clickName: names)
        XCTAssertNil(content.takenBy)
        // With no photographer the first visible line is a detail line, never a blank placeholder.
        XCTAssertEqual(content.allLines.first, "Capture · Mosaic (hex)")
    }

    func test_content_photographerName_resolverApplied() {
        // A caller that CAN resolve the email to a friendly name gets that name; the default shows the email.
        let content = ProvenanceInfoContent(
            stamp: stamp(photographer: "line@greenfield.test"),
            clickName: names,
            photographerName: { $0 == "line@greenfield.test" ? "Ms Petersen" : $0 })
        XCTAssertEqual(content.takenBy, "Taken by Ms Petersen")
    }

    // MARK: Detail lines (reused, identity-free)

    func test_content_detailLines_matchStamp() {
        let content = ProvenanceInfoContent(stamp: stamp(), clickName: names)
        XCTAssertEqual(content.detailLines[0], "Capture · Mosaic (hex)")
        XCTAssertEqual(content.detailLines[1], "Kept 3  Obscured 2  Removed 1")
        XCTAssertEqual(content.detailLines[2], "Greenfield 3B · Swim Squad")
        // Last detail line is the develop time, formatted with the SAME API as the band popup.
        XCTAssertEqual(content.detailLines.last,
                       stamp().timestamp.formatted(date: .abbreviated, time: .shortened))
    }

    /// The detail lines MUST be byte-identical to the Light Table band's builder for the same stamp — proves
    /// the reuse (one line-builder, two surfaces, no drift).
    func test_content_detailLines_reuseBandLineBuilder() {
        let s = stamp()
        let summary = ProvenanceOverlaySummary(stamp: s, clickName: names)
        let bandLines = ProvenancePillContent(summary: summary).lines
        let content = ProvenanceInfoContent(stamp: s, clickName: names)
        XCTAssertEqual(content.detailLines, bandLines)
    }

    func test_content_importMode_rendersImport() {
        let content = ProvenanceInfoContent(stamp: stamp(mode: .import), clickName: names)
        XCTAssertEqual(content.detailLines[0], "Import · Mosaic (hex)")
    }

    func test_content_noClicks_omitsClickLine() {
        let content = ProvenanceInfoContent(stamp: stamp(clicks: []), clickName: names)
        // mode·style, counts, then time — no empty Click line.
        XCTAssertEqual(content.detailLines.count, 3)
        XCTAssertEqual(content.detailLines[0], "Capture · Mosaic (hex)")
        XCTAssertEqual(content.detailLines[1], "Kept 3  Obscured 2  Removed 1")
    }

    // MARK: App-version caption

    func test_content_appVersionLine() {
        let content = ProvenanceInfoContent(stamp: stamp(), clickName: names)
        XCTAssertEqual(content.appVersionLine, "myClick 734 · staging")
        XCTAssertEqual(content.allLines.last, "myClick 734 · staging")
    }

    // MARK: Collapsed / expanded state

    func test_visibleLines_collapsed_showsNothing() {
        let content = ProvenanceInfoContent(stamp: stamp(), clickName: names)
        XCTAssertTrue(content.visibleLines(expanded: false).isEmpty)
    }

    func test_visibleLines_expanded_showsEveryLine() {
        let content = ProvenanceInfoContent(stamp: stamp(), clickName: names)
        XCTAssertEqual(content.visibleLines(expanded: true), content.allLines)
        // Full expected order: headline, mode·style, counts, clicks, time, app version.
        XCTAssertEqual(content.visibleLines(expanded: true), [
            "Taken by line@greenfield.test",
            "Capture · Mosaic (hex)",
            "Kept 3  Obscured 2  Removed 1",
            "Greenfield 3B · Swim Squad",
            stamp().timestamp.formatted(date: .abbreviated, time: .shortened),
            "myClick 734 · staging",
        ])
    }

    // MARK: Identity-free

    func test_accessibilityLabel_carriesResolvedNames_notIds() {
        let content = ProvenanceInfoContent(stamp: stamp(), clickName: names)
        let label = content.accessibilityLabel
        XCTAssertTrue(label.hasPrefix(ProvenanceInfoContent.accessibilityPrefix))
        XCTAssertTrue(label.contains("Greenfield 3B"))
        // The opaque Click uuid must never surface in user-facing copy.
        XCTAssertFalse(label.contains(clickA.uuidString))
    }
}
