import XCTest
import SwiftUI
@testable import MyClick

/// A81 (Carl 2026-08-08, on device build 2369) — THE BAND ROW'S WIDTH LAW: the Lens and Provenance labels NEVER
/// TRUNCATE.
///
/// WHY THIS SUITE HOSTS A REAL LAYOUT INSTEAD OF ASSERTING ARITHMETIC. Every number in this file is a decision
/// SwiftUI makes about how an `HStack` divides a width it does not have enough of — which is precisely the class
/// of question this codebase has been burned by reasoning about instead of rendering. So the band is mounted in a
/// `UIHostingController` inside a window (a hosting controller whose view never reaches one lays out nothing —
/// the same rig `LoupeKeyPhotoPromptTests` and `ChromeTouchClaimTests` use) and the elements' own reported hit
/// rects (`LightTableBandTargetsKey`) are read back. Those rects ARE the drawn geometry: the band publishes them
/// so the loupe's window-level tap observer can swallow them, and they are measured after the fact rather than
/// computed, because their widths are text.
///
/// THE DEFECT THIS PINS, in the measurements taken from the pre-A81 code at exactly these widths:
///
///     band 305pt, counter "73 / 76"   lens 73.3pt (ideal 89.3)   provenance 71.0   spacer 13.0
///     band 294pt, counter "73 / 76"   lens 64.3pt (ideal 89.3)   provenance 67.7 (ideal 71.0)   spacer 14.0
///
/// The first line is Carl's screenshot: "Lens: As Ta..." — a label 16pt short of its glyphs WHILE THE ROW HELD
/// 13pt in a `Spacer`. An `HStack` divides what is left among the members of one priority group, and a `Spacer`
/// in that group takes its share rather than leaving it to a sibling that is about to truncate. X66 had put the
/// Status chip above that group (`.layoutPriority(1)`) and named the labels as the things that give way; A45
/// then seated a 34pt speaker in the same row, and the labels — the only flexible members left — paid for it.
///
/// THE MUTATION THAT MUST FAIL THIS SUITE (run before it was trusted): restore `.layoutPriority(1)` on
/// `LightTableStatusChip` in `LightTableControlBand.body` and drop `labelLayoutPriority` from the two labels.
@MainActor
final class LightTableBandNoTruncateTests: XCTestCase {

    // MARK: - the widths this suite measures at, and why they are these numbers

    /// THE FILMSTRIP'S REAL BAND WIDTH, measured off the shipped rig rather than assumed: the centred plate's
    /// picture aperture is 305pt on an iPhone 17 Pro and ~295pt on an iPhone 12 mini. The band is seated at that
    /// aperture, so it barely varies with the screen — the strip plate is sized by the picture, not the glass.
    /// That is why the DEFECT is driven by the COUNTER, not by the device: "73 / 76" is 11pt wider than "3 / 3".
    private let stripBandWidth: CGFloat = 305
    /// The narrowest band any supported device presents — measured off the shipped rig on an iPhone 12 mini,
    /// the floor of the iPhone 12+ deployment target: its centred plate is 312.7pt, less two 6pt film gutters.
    private let narrowestBandWidth: CGFloat = 300

    /// Carl's own counter on build 2369 — a 76-photo table. Two digits either side of the slash.
    private let realCounter = "73 / 76"
    /// The worst case the counter can reach: a three-figure table (a Mode B school import), which is the widest
    /// `index / total` the chip will ever be asked to draw.
    private let worstCounter = "873 / 976"

    // MARK: - the rig

    private final class TargetBox { var rects: [CGRect] = [] }

    /// The band's DRAWN element rects, in leading-to-trailing order: Lens, Provenance, the speaker (when the
    /// strip's sound glyph is mounted) and the Status chip. Read back from the band's own published targets.
    private func rects(width: CGFloat, counter: String, lensName: String? = nil,
                       sound: Bool = true) -> [CGRect] {
        let box = TargetBox()
        let band = LightTableControlBand(
            lens: (label: LensCornerLabel(activeLensName: lensName),
                   context: ContributingClicksContext(contributingClickIDs: [], resolveName: { _ in "" })),
            provenance: provenanceSummary,
            statusCounter: counter,
            statusMode: .video,
            sound: sound ? (state: PlaybackSoundState.unknown, onToggle: {}) : nil)
        let root = band
            .frame(width: width, height: LightTableControlBandLayout.baseRowHeight)
            .coordinateSpace(name: LightTableBandHitGate.targetSpace)
            .onPreferenceChange(LightTableBandTargetsKey.self) { box.rects = $0 }
        let host = UIHostingController(rootView: root)
        host.view.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        // A window is not optional — a `UIHostingController` whose view never reaches one lays out nothing.
        let window = UIWindow(frame: host.view.frame)
        window.rootViewController = host
        window.isHidden = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        return box.rects.sorted { $0.minX < $1.minX }
    }

    /// A view's IDEAL width — what it draws at when nothing is competing for the row. The bar every label
    /// measurement in this suite is held against.
    private func idealWidth<V: View>(_ view: V) -> CGFloat {
        UIHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: CGFloat.greatestFiniteMagnitude,
                                     height: CGFloat.greatestFiniteMagnitude)).width
    }

    private func lensIdeal(_ name: String? = nil) -> CGFloat {
        idealWidth(LensBandLabel(label: LensCornerLabel(activeLensName: name),
                                 context: ContributingClicksContext(contributingClickIDs: [],
                                                                    resolveName: { _ in "" })))
    }
    private var provenanceIdeal: CGFloat { idealWidth(ProvenanceBandLabel(summary: provenanceSummary)) }
    private func chipIdeal(_ counter: String) -> CGFloat {
        idealWidth(LightTableStatusChip(counter: counter, mode: .video))
    }

    private var provenanceSummary: ProvenanceOverlaySummary {
        ProvenanceOverlaySummary(
            frame: LightTableFrame(id: UUID(), thumbnail: grey(8), contributingClickIDs: []),
            clickName: { _ in nil })
    }

    private func grey(_ side: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    // MARK: - THE RULE

    /// CARL'S CASE, EXACTLY. The strip's real band width, his real counter, the strip's sound glyph mounted.
    /// Pre-A81 this rendered the Lens label at 73.3pt against an ideal of 89.3 — the "Lens: As Ta..." he filmed.
    func test_lensAndProvenance_renderInFull_atTheStripBandWidth_withARealCounter() {
        let r = rects(width: stripBandWidth, counter: realCounter)
        XCTAssertEqual(r.count, 4, "Lens, Provenance, the speaker and the chip all report a target")
        XCTAssertEqual(r[0].width, lensIdeal(), accuracy: 0.5,
                       "\"Lens: As Taken\" must render in full — this measured 73.3pt against 89.3 on build 2369")
        XCTAssertEqual(r[1].width, provenanceIdeal, accuracy: 0.5, "and so must \"Provenance\"")
    }

    /// THE RULE HOLDS STRUCTURALLY, NOT JUST AT HIS WIDTH. The narrowest band any supported device presents,
    /// carrying the widest counter the chip can ever be asked to draw. Pre-A81 BOTH labels truncated here.
    func test_lensAndProvenance_renderInFull_atTheNarrowestBand_withTheWorstCounter() {
        let r = rects(width: narrowestBandWidth, counter: worstCounter)
        XCTAssertEqual(r[0].width, lensIdeal(), accuracy: 0.5)
        XCTAssertEqual(r[1].width, provenanceIdeal, accuracy: 0.5)
    }

    /// The rule is a floor, not a coincidence of one width: sweep the band from the narrowest supported plate up
    /// past the widest, at both counters, and the labels must be at their ideal width at every step.
    func test_labelsNeverTruncate_acrossEveryBandWidthAndCounter() {
        for width in stride(from: CGFloat(280), through: 420, by: 5) {
            for counter in ["1 / 1", realCounter, worstCounter] {
                let r = rects(width: width, counter: counter)
                XCTAssertEqual(r[0].width, lensIdeal(), accuracy: 0.5,
                               "Lens truncated at band \(width) with counter \(counter)")
                XCTAssertEqual(r[1].width, provenanceIdeal, accuracy: 0.5,
                               "Provenance truncated at band \(width) with counter \(counter)")
            }
        }
    }

    // MARK: - THE DEFECT'S SHAPE: a spacer holding space while a label is short

    /// THE BUG AS A SHAPE, so a future regression is caught even if it arrives by a different mechanism. Whatever
    /// the row does under pressure, it must never hold a gap between the Provenance target and the speaker while
    /// a label is short of its glyphs. Pre-A81 that gap measured 22pt (13pt of `Spacer` plus the two 4pt stack
    /// gaps) with the Lens label 16pt short — which, with the labels' own hit slop and the speaker's internal tap
    /// padding either side of it, is the ~38pt of daylight Carl measured off his screenshot.
    func test_theRowNeverHoldsAGapWhileALabelIsShort() {
        for width in stride(from: CGFloat(280), through: 340, by: 4) {
            let r = rects(width: width, counter: worstCounter)
            let lensShortfall = lensIdeal() - r[0].width
            let gapToSpeaker = r[2].minX - r[1].maxX
            if lensShortfall > 0.5 {
                XCTAssertLessThanOrEqual(
                    gapToSpeaker, LightTableControlBandLayout.gapMinWidth + 2 * LightTableControlBandLayout.labelStackSpacing + 0.5,
                    "band \(width): the Lens label is \(lensShortfall)pt short while the row holds "
                    + "\(gapToSpeaker)pt — the gap must be at its floor before any glyph is given up")
            }
        }
    }

    // MARK: - WHAT YIELDS INSTEAD (the chip, and only after the gap)

    /// The chip is the row's designated yielder, and the ORDER is what this pins: the gap gives first, and the
    /// counter only shortens once the gap has almost nothing left.
    ///
    /// WHY "ALMOST" AND NOT "EXACTLY". Ranking the gap beneath the glyphs (`gapLayoutPriority`) is what stops it
    /// outbidding them, but SwiftUI still leaves a few points in the most flexible child when it shares out a
    /// deficit — measured at 4.7pt of gap at a 280pt band, which is 20pt narrower than any supported device
    /// presents. The guarantee that matters is stated as it measures: the gap is down to single figures before a
    /// glyph gives anything, and the glyph that gives is never a label.
    func test_theGapAbsorbsSurplusFirst_andTheCounterOnlyYieldsOnceItIsSpent() {
        let floor = LightTableControlBandLayout.gapMinWidth + 2 * LightTableControlBandLayout.labelStackSpacing

        let roomy = rects(width: 420, counter: realCounter)
        XCTAssertEqual(roomy[3].width, chipIdeal(realCounter), accuracy: 0.5,
                       "with room to spare the chip draws at its ideal width")
        XCTAssertGreaterThan(roomy[2].minX - roomy[1].maxX, floor + 40,
                             "and the surplus sits in the gap, which is what a gap is for")

        // THE PRODUCTION CASE, at the narrowest band any supported device presents and Carl's own counter:
        // nothing gives at all. Removing the state dot (A81's other half) is what bought this — it took ~11pt
        // out of the chip, and the row needs 297.3pt of the 300.7pt that band has.
        let narrow = rects(width: narrowestBandWidth, counter: realCounter)
        XCTAssertEqual(narrow[0].width, lensIdeal(), accuracy: 0.5)
        XCTAssertEqual(narrow[3].width, chipIdeal(realCounter), accuracy: 0.5,
                       "at the narrowest supported band the real counter still draws whole")

        // Past that — a three-figure table — the counter is what pays, and the gap is spent by then.
        let tight = rects(width: 280, counter: worstCounter)
        XCTAssertLessThanOrEqual(tight[2].minX - tight[1].maxX, floor + 6,
                                 "the gap is down to single figures before a glyph gives anything")
        XCTAssertLessThan(tight[3].width, chipIdeal(worstCounter) - 0.5,
                          "and the counter — not a label — is what gave way")
    }

    // MARK: - THE STATE DOT IS GONE: the plate is cropped, and the chip rides right

    /// "Crop the panel behind it." The chip's plate must be its CONTENT plus its own 7pt-a-side padding and
    /// nothing else — no dead cell where the state dot and its 5pt of stack spacing used to sit. Measured against
    /// the content built independently here, so re-adding a spacer, a placeholder or the dot itself fails.
    func test_theChipPlateIsItsContentPlusItsOwnPadding_withNoDeadCellWhereTheDotWas() {
        let content = HStack(spacing: 5) {
            ShutterModeIcon(mode: .video, size: 13, isRecording: false)
            Text(realCounter)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .lineLimit(1)
        }
        XCTAssertEqual(chipIdeal(realCounter), idealWidth(content) + 14, accuracy: 0.5,
                       "the plate is the glyph, the counter and 7pt a side — nothing more")
    }

    /// "Move the panel — glyph and counter — over to the right." The chip is TRAILING-ANCHORED in the row, so
    /// cropping the plate is what moves its contents right rather than leaving a hole: its right edge stays
    /// pinned `contentInset` in from the band's edge whatever it measures, and its left edge is what moves.
    func test_theChipIsTrailingAnchored_soTheFreedSpaceMovesItRight() {
        let inset: CGFloat = 10          // the filmstrip's `contentInset`, this band's default
        for counter in ["1 / 1", realCounter, worstCounter] {
            let r = rects(width: stripBandWidth, counter: counter)
            XCTAssertEqual(r[3].maxX, stripBandWidth - inset, accuracy: 0.5,
                           "the chip's trailing edge is pinned, so a narrower plate rides right")
        }
    }

    /// The chip opens nothing and its tap is a SWALLOW — device-proven, and it must survive the resize. The
    /// reported target is what the loupe's window-level tap observer checks, so it has to be the plate's new
    /// width at the row's FULL height, and a tap inside it must still be claimed by the band.
    func test_theNarrowerChipStillSwallowsTaps() {
        let r = rects(width: stripBandWidth, counter: realCounter)
        let chip = r[3]
        XCTAssertEqual(chip.height, LightTableControlBandLayout.baseRowHeight, accuracy: 0.5,
                       "a 21pt plate is still a 34pt target")
        XCTAssertEqual(chip.width, chipIdeal(realCounter), accuracy: 0.5)
        XCTAssertTrue(LightTableBandHitGate.swallowsTap(CGPoint(x: chip.midX, y: chip.minY + 2),
                                                        targets: r, bandVisible: true),
                      "high in the chip's row is still the chip's — not a manual mask on the photo behind it")
    }

    // MARK: - THE LOUPE MOUNTS THIS SAME STRUCT (sound: nil)

    /// The loupe passes `sound: nil` — its transport row already carries a speaker — so its row is the two
    /// labels and the chip. The same rule has to hold there, and the missing 34pt must not be the only reason it
    /// does: the loupe also insets its text further (22pt a side), so it is the TIGHTER of the two surfaces per
    /// point of band width.
    func test_theLoupesMountObeysTheSameRule() {
        for width in stride(from: CGFloat(280), through: 420, by: 10) {
            let r = rects(width: width, counter: worstCounter, sound: false)
            XCTAssertEqual(r.count, 3, "no speaker in the loupe's copy of this band")
            XCTAssertEqual(r[0].width, lensIdeal(), accuracy: 0.5, "Lens truncated in the loupe at \(width)")
            XCTAssertEqual(r[1].width, provenanceIdeal, accuracy: 0.5,
                           "Provenance truncated in the loupe at \(width)")
        }
    }

    // MARK: - THE ONE CASE THE RULE CANNOT SAVE, pinned so it is a decision and not a surprise

    /// AN ACTIVE LENS DRAWS THE CLICK'S NAME in place of "As Taken", and a long one is wider than the whole band
    /// — the repro roster's "Greenfield Primary School Marketing" is the standing example. No priority ordering
    /// can make that fit beside a counter and a control, so it still truncates. What A81 guarantees is the
    /// ORDER: it truncates LAST, after the gap is at its floor and the counter has given up everything it can.
    func test_anOverlongActiveLensNameStillTruncates_butOnlyAfterEverythingElseHasGiven() {
        let long = "Greenfield Primary School Marketing"
        XCTAssertGreaterThan(lensIdeal(long) + provenanceIdeal + 34 + chipIdeal(worstCounter),
                             stripBandWidth,
                             "the premise: this name cannot share the row with a counter and a control")

        let r = rects(width: stripBandWidth, counter: worstCounter, lensName: long)
        XCTAssertLessThan(r[0].width, lensIdeal(long), "so it has to give — that is arithmetic, not a rule")
        XCTAssertEqual(r[2].minX - r[1].maxX,
                       LightTableControlBandLayout.gapMinWidth
                       + 2 * LightTableControlBandLayout.labelStackSpacing, accuracy: 0.5,
                       "but the gap is at its floor first")
        XCTAssertLessThan(r[3].width, chipIdeal(worstCounter) - 0.5,
                          "and the counter has given what it can before the name does")
        XCTAssertEqual(r[2].width, 34, accuracy: 0.5, "the speaker is a tap target and never shrinks")
    }
}
