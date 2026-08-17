import XCTest
import SwiftUI
@testable import MyClick

/// A66 (Carl 2026-08-13, photographed on device build 2412) — THE BACKDROP'S CONTAINMENT LAW: whatever
/// `FrostedViewfinderBackdrop` is proposed, that is the size it reports back. It can shrink to fit; it can never
/// grow past the glass it was handed.
///
/// THE DEFECT THIS PINS. The backdrop drew its camera frame as a bare
/// `Image(decorative:).resizable().scaledToFill()` with no frame pin and no clip, inside a `ZStack` that ends
/// `.ignoresSafeArea()`. An UN-PINNED `scaledToFill` reports its OVERFLOWED extent as its layout size, and a
/// `ZStack` sizes to the union of its children — so the whole backdrop reported the overflow, and every parent
/// that measured through it measured a PHANTOM screen. With the 3:4 frames this camera publishes, a portrait
/// proposal inflates by exactly 4/3 on the width:
///
///     iPhone 12 mini   proposal  375 x 728   reported  546.00 x 728   (the -LoupeDiagnostic dump: screen
///                                                                      546 x 820 vs resolvedScreen 375 x 812)
///     iPhone 17 Pro    proposal  402 x 778   reported  583.67 x 778   (583.5 quoted at LightTableLayout:509)
///     app root         proposal  402 x 874   reported  655.67 x 874   (655.5 quoted at MyClickApp:456)
///
/// Those are the numbers THIS SUITE measured off the pre-fix code, and they are the documented ones rounded UP
/// to the 3x device's 1/3pt grid: 583.5 -> 583.67, 655.5 -> 655.67, and 546 already lands on it. The rounding is
/// why the assertions carry a half-point accuracy rather than demanding exact equality.
///
/// The SAME defect was convicted once before and only half-fixed: the viewfinder's back-layer copy was reverted
/// to `Color.black` (`ViewfinderView.swift`, "~45% inflation" — and 546/375 = 1.456), but the two copies inside
/// the Light Table overlay survived (`LightTableView`, `LightTableInspectEditor`). CARL'S TWO PHOTOGRAPHED
/// SYMPTOMS come from the loupe anchoring its correct 375-wide true-glass container at the PHANTOM's centre: the
/// frame sat inset on the left and hung ~85pt off the right edge (`(546 - 375) / 2`), taking the render-progress
/// ring's vertical segments off-glass with it, and the backdrop painted out past the frame on the left.
///
/// WHY THIS SUITE MOUNTS A REAL LAYOUT INSTEAD OF ASSERTING ARITHMETIC. "What size does an un-pinned
/// `scaledToFill` report to its parent" is a question about what SwiftUI does, not about what we compute — the
/// exact class of question this codebase has twice been burned by reasoning about instead of rendering. So the
/// backdrop is mounted in a `UIHostingController` and asked directly (`sizeThatFits(in:)`), and corroborated by
/// a window-mounted rig that reads the size the backdrop actually laid out at (the rig
/// `LightTableBandNoTruncateTests` / `ChromeTouchClaimTests` use). The numbers above are the ones this suite
/// measured off the pre-fix code.
///
/// THE MUTATION THAT MUST FAIL THIS SUITE (run before it was trusted): drop the `Color.clear` host + `.clipped()`
/// from `FrostedViewfinderBackdrop.layers` and put the bare `.resizable().scaledToFill()` image back in the
/// `ZStack`. Every `reportsExactlyItsProposal` case then reports the inflated width.
@MainActor
final class FrostedBackdropContainmentTests: XCTestCase {

    // MARK: - the proposals, in the device numbers that produced the bug

    /// The three real proposals the three historical bleed sites hand this backdrop, each with the phantom width
    /// a 3:4 fill inflated it to. `phantom` is what the pre-fix code reported; `size` is what it must report now.
    private struct DeviceProposal {
        let name: String
        let size: CGSize
        /// height * 3/4 — the fill's overflowed width for a 3:4 portrait frame.
        var phantom: CGFloat { size.height * 3 / 4 }
    }

    private let proposals = [
        DeviceProposal(name: "iPhone 12 mini (the -LoupeDiagnostic dump)", size: CGSize(width: 375, height: 728)),
        DeviceProposal(name: "iPhone 17 Pro loupe", size: CGSize(width: 402, height: 778)),
        DeviceProposal(name: "app root", size: CGSize(width: 402, height: 874)),
    ]

    // MARK: - the containment law

    func test_backdrop_reportsExactlyItsProposal_forAPortraitFrameOnEveryDevice() {
        // THE LAW, on all three sites at once. A 3:4 portrait frame is what the camera publishes in portrait, and
        // it is the shape that inflates a portrait proposal on the WIDTH — the axis both of Carl's symptoms lie on.
        let frame = image(width: 300, height: 400)
        for proposal in proposals {
            let reported = reportedSize(frame: frame, proposal: proposal.size)
            XCTAssertEqual(reported.width, proposal.size.width, accuracy: 0.5,
                           "\(proposal.name): the backdrop must report the width it was proposed")
            XCTAssertEqual(reported.height, proposal.size.height, accuracy: 0.5,
                           "\(proposal.name): the backdrop must report the height it was proposed")
        }
    }

    func test_backdrop_reportsExactlyItsProposal_forALandscapeFrame() {
        // The other orientation, which inflates HARDER: a 4:3 landscape frame filling a 375x728 portrait proposal
        // scales to the height and overflows to 971pt wide (728 * 4/3, rounded up the device's 1/3pt grid) — 2.6x
        // the glass. The camera publishes landscape frames whenever the phone is turned, so this is a shipping
        // case, not a contrived one.
        let proposal = CGSize(width: 375, height: 728)
        let reported = reportedSize(frame: image(width: 400, height: 300), proposal: proposal)
        XCTAssertEqual(reported.width, proposal.width, accuracy: 0.5,
                       "a landscape frame must not widen the backdrop either")
        XCTAssertEqual(reported.height, proposal.height, accuracy: 0.5)
    }

    func test_backdrop_reportsExactlyItsProposal_onBothTreatments() {
        // BOTH treatments, because both had a bleed site. `.glassCard` is the Light Table / card look (the two
        // copies that survived the first conviction); `.viewfinder` is the letterbox-bar look whose back-layer copy
        // was reverted to `Color.black` in `ViewfinderView` precisely BECAUSE it inflated the device-size capture.
        // Containing it at the source is what makes re-doing those frosted bars safe.
        let proposal = CGSize(width: 402, height: 874)
        let frame = image(width: 300, height: 400)
        for treatment in [FrostedViewfinderBackdrop.Treatment.glassCard, .viewfinder] {
            let reported = reportedSize(frame: frame, treatment: treatment, proposal: proposal)
            XCTAssertEqual(reported.width, proposal.width, accuracy: 0.5,
                           "\(treatment): the backdrop must report the width it was proposed")
            XCTAssertEqual(reported.height, proposal.height, accuracy: 0.5, "\(treatment)")
        }
    }

    func test_backdrop_withNoFrame_stillReportsExactlyItsProposal() {
        // The no-frame path (cold launch, the camera-permission prompt, any rig) never had the defect — the
        // fallback is a flat `Color`. Pinned so the containment work cannot regress the case it was never about.
        let proposal = CGSize(width: 375, height: 728)
        let reported = reportedSize(frame: nil, proposal: proposal)
        XCTAssertEqual(reported.width, proposal.width, accuracy: 0.5)
        XCTAssertEqual(reported.height, proposal.height, accuracy: 0.5)
    }

    func test_backdrop_laidOutInAWindow_neverGrowsPastTheGlass() {
        // THE CORROBORATOR. `sizeThatFits` asks the backdrop what it WOULD report; this asks what it ACTUALLY laid
        // out at, mounted in a real window at the 12 mini's glass — the configuration the diagnostic dump was
        // taken in. It is a second instrument on the same law, because this defect has now shipped twice.
        //
        // READ THE TWO AXES DIFFERENTLY, and deliberately. The WIDTH is the defect's axis and is asserted exactly:
        // it must be the full 375. The HEIGHT is asserted only as a ceiling, because the backdrop ends
        // `.ignoresSafeArea()` — it lays out at the window's SAFE height (674 here) and then draws out past it, so
        // demanding 728 would be asserting against the rig's window rather than against the code. What matters on
        // both axes is the same thing: nothing GREW.
        //
        // This rig catches the defect too. Pre-fix, the ZStack took the union of `Color.black` (375 wide) and the
        // fill's overflow (674 * 3/4 = 505.5), so this measured 505.5 — a smaller phantom than `sizeThatFits`'s
        // 546 only because the safe-area-reduced height feeds it, and still 130pt past the glass.
        let proposal = CGSize(width: 375, height: 728)
        let measured = laidOutSize(frame: image(width: 300, height: 400), proposal: proposal)
        XCTAssertEqual(measured.width, proposal.width, accuracy: 0.5,
                       "laid out in a window the backdrop occupies the real glass, not a phantom")
        XCTAssertLessThanOrEqual(measured.height, proposal.height + 0.5,
                                 "the backdrop never lays out taller than the glass it was given")
    }

    // MARK: - the defeated path, kept as arithmetic so the numbers stay readable

    func test_theInflation_wouldHangTheLoupeFrameOffTheRightEdge_provingTheFixMatters() {
        // WHY IT MATTERED, in Carl's two symptoms. The loupe sizes its true-glass container correctly (375) and
        // then `.position`s its centre at the enclosing geo's centre. When that geo is the phantom 546, the
        // container's centre lands at 273 instead of 187.5 — the whole frame slides 85.5pt right, so its left edge
        // sits inset on the glass and its right edge (and the render-progress ring's vertical segments, which ride
        // that edge) hangs off. The backdrop, being the thing that IS 546 wide, paints out the other side.
        let trueWidth: CGFloat = 375
        let phantomWidth: CGFloat = 546                      // 728 * 3/4, the measured dump value
        let slide = (phantomWidth - trueWidth) / 2
        XCTAssertEqual(slide, 85.5, accuracy: 0.0001, "the frame slides half the inflation to the right")
        XCTAssertGreaterThan(trueWidth / 2 + slide + trueWidth / 2, trueWidth,
                             "the frame's right edge runs off the real glass — Carl's photograph")
    }

    // MARK: - the rig

    /// What the backdrop REPORTS for a given proposal — the number every parent measures it by, and the number
    /// the defect corrupted. `sizeThatFits(in:)` is the direct question; no window needed to ask it.
    private func reportedSize(frame: CGImage?,
                              treatment: FrostedViewfinderBackdrop.Treatment = .glassCard,
                              proposal: CGSize) -> CGSize {
        UIHostingController(rootView: FrostedViewfinderBackdrop(frame: frame, treatment: treatment))
            .sizeThatFits(in: proposal)
    }

    /// The size the backdrop ACTUALLY LAID OUT AT, read back from a `GeometryReader` in its own `.background`
    /// (a background is sized to its host, so it reports the host's own frame). Mounted in a window because a
    /// `UIHostingController` whose view never reaches one lays out nothing.
    ///
    /// The size is read straight out of the `GeometryReader` rather than published as a PreferenceKey: SwiftUI
    /// does not propagate preferences out of a `.background` to the host's parent, so a preference-based rig here
    /// reports `.zero` forever — which, measured against a `.zero` default, is the kind of rig that passes while
    /// measuring nothing. The expectation makes the read explicit and BOUNDED: if the background never lays out,
    /// this fails loudly instead of returning a green zero.
    private func laidOutSize(frame: CGImage?, proposal: CGSize) -> CGSize {
        final class Box { var size: CGSize = .zero }
        let box = Box()
        let measured = expectation(description: "the backdrop reports its laid-out size")
        let root = FrostedViewfinderBackdrop(frame: frame)
            .background(GeometryReader { geo -> Color in
                if box.size == .zero, geo.size != .zero {
                    box.size = geo.size
                    measured.fulfill()
                }
                return Color.clear
            })
        let host = UIHostingController(rootView: root)
        host.view.frame = CGRect(origin: .zero, size: proposal)
        let window = UIWindow(frame: host.view.frame)
        window.rootViewController = host
        window.isHidden = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        wait(for: [measured], timeout: 5)
        return box.size
    }

    /// A flat grey `CGImage` at an exact aspect ratio — the ratio is the whole point, the pixels are not.
    private func image(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }
}
