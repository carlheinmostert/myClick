import XCTest
import SwiftUI
import UIKit
@testable import MyClick

/// C24 — TAP OWNERSHIP. "If I tap any surface owned by the FT, the tap belongs to the FT… the background should
/// never receive the tap." (Carl, 2026-07-27.) And its corollary, device-approved at C-T11: where nothing is
/// DRAWN, the tap correctly reaches the photo.
///
/// THREE LAYERS OF TEST, deliberately, because the C8 lesson is that geometry alone ships phantoms:
///
///   1. THE DECISION (`ChromeTouchClaims`, `LoupeTapAdmission`) — pure routing, including the case that IS the
///      defect: a point inside the loupe's own tracked bounds that lands on drawn chrome must NOT be the loupe's.
///   2. THE LIFECYCLE (`ChromeTouchClaimRegistry`) — real UIKit views entering and leaving a real window, because
///      "mounting registers, unmounting deregisters" is the promise that replaced the hand-wired PreferenceKey.
///   3. THE COMPOSITION CENSUS — each real surface mounted in a `UIHostingController` inside a window, laid out,
///      and its UIView tree WALKED for live claims. This is the layer C8 says pure geometry cannot replace: a
///      phantom drag handle shipped with a green suite because every rect it computed was right and the view was
///      simply mounted where it should not have been. Walking the rendered tree sees composition; arithmetic
///      about constants does not.
///
/// C24b ADDS THE SURFACE SCOPE, and it is tested at all three layers for the same reason. The regression it
/// closes was invisible to geometry twice over: the camera's toolbar had the RIGHT rect, was NOT hidden, was NOT
/// transparent and was NOT detached — it was merely buried under the Light Table, mounted forever because
/// `RingNavShell` keeps `ViewfinderView` alive as its base layer. So the tests here pin the ROUTING decision (a
/// camera claim must not answer a Light Table tap), the MOUNT decision (`ViewfinderChromeMount` — the camera's
/// toolbar must not exist while another surface is on screen), and the two together in a rendered tree.
///
/// NOTE ON WHY THE CLAIM IS HIT-TRANSPARENT, which is also why this suite can exist where its predecessor could
/// not: the retired `FloatingToolPillHitTests` plate probe asserted through `hitTest`, and a representable's real
/// UIView always wins UIKit hit-testing over pure-SwiftUI content above it, so the test could never validly pass.
/// `ChromeTouchClaimView` is `isUserInteractionEnabled = false` and returns nil from `hitTest`; these tests read
/// its FRAME, never a hit-test result, so that trap does not apply.
final class ChromeTouchClaimTests: XCTestCase {

    // MARK: - 1. The decision

    func test_claim_ownsAPointOnADrawnSurface() {
        let claims = [ChromeTouchClaim(label: "toolbar", rect: CGRect(x: 100, y: 600, width: 200, height: 46))]
        XCTAssertEqual(ChromeTouchClaims.claim(at: CGPoint(x: 200, y: 620), in: claims)?.label, "toolbar")
        XCTAssertNil(ChromeTouchClaims.claim(at: CGPoint(x: 99, y: 620), in: claims),
                     "just outside the drawn plate is the picture's — the corollary, not a rounding allowance")
        XCTAssertNil(ChromeTouchClaims.claim(at: CGPoint(x: 200, y: 500), in: claims))
    }

    /// A surface mid-layout, or one that reports nothing, must never swallow. A `.null` rect in particular
    /// carries NaNs, and `CGRect.contains` on a null rect is false — asserted rather than assumed, because the
    /// band's own gate had to state the same rule and getting it wrong makes the whole picture untappable.
    func test_claim_ignoresDegenerateRects() {
        let claims = [
            ChromeTouchClaim(label: "null", rect: .null),
            ChromeTouchClaim(label: "empty", rect: .zero),
            ChromeTouchClaim(label: "sliver", rect: CGRect(x: 10, y: 10, width: 0, height: 40)),
        ]
        XCTAssertNil(ChromeTouchClaims.claim(at: CGPoint(x: 10, y: 10), in: claims))
        XCTAssertNil(ChromeTouchClaims.claim(at: .zero, in: claims))
        XCTAssertFalse(ChromeTouchClaims.claims(CGPoint(x: 10, y: 30), in: claims))
    }

    // MARK: - 2. The loupe's admission gate (the routing decision, not the rectangles)

    /// THE DEFECT, AS A TEST. The tap is inside the loupe's tracked bounds — it always is, the tracked view fills
    /// the glass — and it lands on a drawn toolbar surface. Before C24 the gate answered "yes, the loupe's", so
    /// tapping "Apply focus" fired the face marker underneath it as well as the button.
    func test_admission_refusesAChromeTapThatIsInsideTheLoupeBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
        let verdict = LoupeTapAdmission.verdict(
            point: CGPoint(x: 200, y: 120),
            bounds: bounds,
            modalPresented: false,
            chromeClaim: ChromeTouchClaim(label: "toolbar.chrome.cluster",
                                          rect: CGRect(x: 60, y: 90, width: 280, height: 60)))
        XCTAssertEqual(verdict, .refuseChrome("toolbar.chrome.cluster"))
    }

    /// The corollary. Same bounds, no claim under the finger — the picture gets the tap, exactly as it must for
    /// face markers, manual masks and the identity menu to keep working.
    func test_admission_observesAPhotoTap() {
        let verdict = LoupeTapAdmission.verdict(
            point: CGPoint(x: 200, y: 400),
            bounds: CGRect(x: 0, y: 0, width: 402, height: 874),
            modalPresented: false,
            chromeClaim: nil)
        XCTAssertEqual(verdict, .observe)
    }

    /// X29 still outranks everything: a presented sheet owns the glass above any chrome.
    func test_admission_modalOutranksChrome() {
        let verdict = LoupeTapAdmission.verdict(
            point: CGPoint(x: 200, y: 120),
            bounds: CGRect(x: 0, y: 0, width: 402, height: 874),
            modalPresented: true,
            chromeClaim: ChromeTouchClaim(label: "toolbar", rect: CGRect(x: 0, y: 0, width: 402, height: 200)))
        XCTAssertEqual(verdict, .refuseModal)
    }

    /// The bounds test survives, and stays LAST: it is the weakest of the three, because the tracked view spans
    /// the whole glass. Ordering it first is precisely what made every toolbar tap look like a photo tap.
    func test_admission_refusesOutsideTheTrackedBounds() {
        let verdict = LoupeTapAdmission.verdict(
            point: CGPoint(x: 900, y: 400),
            bounds: CGRect(x: 0, y: 0, width: 402, height: 874),
            modalPresented: false,
            chromeClaim: nil)
        XCTAssertEqual(verdict, .refuseOutsideLoupe)
    }

    // MARK: - 3. Registry lifecycle (real views, real window)

    @MainActor
    func test_registry_registersOnWindowEntryAndDeregistersOnExit() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.makeKeyAndVisible()
        let claim = ChromeTouchClaimView(label: "test.surface")
        claim.frame = CGRect(x: 40, y: 100, width: 120, height: 44)

        XCTAssertNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 100, y: 120), in: window),
                     "an unmounted surface claims nothing")

        window.addSubview(claim)
        XCTAssertEqual(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 100, y: 120), in: window)?.label,
                       "test.surface",
                       "mounting IS registration — that is what replaced the hand-wired PreferenceKey")

        claim.removeFromSuperview()
        XCTAssertNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 100, y: 120), in: window),
                     "unmounting IS deregistration — a dismissed surface must not keep swallowing the picture")
    }

    /// The rect is read LIVE in window coordinates, so a surface that MOVES takes its claim with it. This is the
    /// property that removes the whole class of stale-rect bug the reported-rect plumbing has to guard against.
    @MainActor
    func test_registry_followsASurfaceThatMoves() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.makeKeyAndVisible()
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.addSubview(host)
        let claim = ChromeTouchClaimView(label: "mover")
        claim.frame = CGRect(x: 0, y: 0, width: 100, height: 40)
        host.addSubview(claim)

        XCTAssertTrue(ChromeTouchClaimRegistry.claims(in: window).contains { $0.label == "mover" })
        XCTAssertNotNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 50, y: 20), in: window))

        claim.frame = claim.frame.offsetBy(dx: 200, dy: 500)
        XCTAssertNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 50, y: 20), in: window),
                     "the vacated position belongs to the picture again")
        XCTAssertNotNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 250, y: 520), in: window),
                        "the claim is measured at tap time, never cached")
    }

    /// Window scoping: a claim living in another window cannot suppress this window's taps. `b` is un-hidden
    /// explicitly because a freshly-built `UIWindow` starts hidden, and a hidden window's claims are correctly
    /// ineligible — which would make the second assertion pass for the wrong reason.
    @MainActor
    func test_registry_ignoresAClaimInAnotherWindow() {
        let a = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let b = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        a.makeKeyAndVisible()
        b.isHidden = false
        let claim = ChromeTouchClaimView(label: "elsewhere")
        claim.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        b.addSubview(claim)
        XCTAssertNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 100, y: 100), in: a))
        XCTAssertNotNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 100, y: 100), in: b))
    }

    /// Invisible is not owned. A hidden or fully-transparent ancestor makes the claim ineligible — the corollary
    /// again: you cannot own a tap on something the user cannot see.
    @MainActor
    func test_registry_ignoresAHiddenOrTransparentSurface() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.makeKeyAndVisible()
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.addSubview(host)
        let claim = ChromeTouchClaimView(label: "fading")
        claim.frame = CGRect(x: 0, y: 0, width: 120, height: 44)
        host.addSubview(claim)
        XCTAssertNotNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 10, y: 10), in: window))

        host.isHidden = true
        XCTAssertNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 10, y: 10), in: window))
        host.isHidden = false
        host.alpha = 0
        XCTAssertNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 10, y: 10), in: window))
    }

    /// The claim's own view is the one hidden, not an ancestor — the same refusal, stated separately because the
    /// walk starts AT the claim and an off-by-one that skipped the first link would still pass the test above.
    @MainActor
    func test_registry_ignoresAClaimWhoseOwnViewIsHidden() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.makeKeyAndVisible()
        let claim = ChromeTouchClaimView(label: "self.hidden")
        claim.frame = CGRect(x: 0, y: 0, width: 120, height: 44)
        window.addSubview(claim)
        XCTAssertNotNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 10, y: 10), in: window))

        claim.isHidden = true
        XCTAssertNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 10, y: 10), in: window),
                     "a hidden plate draws nothing, so it owns nothing")
        claim.isHidden = false
        claim.alpha = 0
        XCTAssertNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 10, y: 10), in: window),
                     "a fully transparent plate draws nothing either")
    }

    /// DETACHED IS NOT DRAWN, and deregistration must PROPAGATE DOWN. The test above removes the claim view
    /// itself; here an ANCESTOR is lifted out of the window and the claim — un-hidden, opaque, laid out, and
    /// blissfully unaware — must stop claiming too. That is the promise "mounting IS registration" makes about
    /// subtrees, and it is the one that carries the real chrome, where a claim is always several layers below the
    /// thing SwiftUI actually unmounts.
    @MainActor
    func test_registry_ignoresAClaimInADetachedSubtree() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.makeKeyAndVisible()
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.addSubview(host)
        let claim = ChromeTouchClaimView(label: "detached")
        claim.frame = CGRect(x: 0, y: 0, width: 120, height: 44)
        host.addSubview(claim)
        XCTAssertNotNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 10, y: 10), in: window))

        host.removeFromSuperview()
        XCTAssertNil(ChromeTouchClaimRegistry.claim(at: CGPoint(x: 10, y: 10), in: window),
                     "a subtree lifted out of the window is not drawn, so it claims nothing")
        XCTAssertTrue(ChromeTouchClaimRegistry.claims(in: window).isEmpty,
                      "and it is absent from the census entirely, not merely un-honoured")
    }

    // MARK: - 3b. The surface scope (C24b — drawn is not the same as ON SCREEN)

    /// THE C24b DEFECT, AS A ROUTING TEST. Two toolbars are mounted in one window because `RingNavShell` keeps
    /// `ViewfinderView` alive underneath the Light Table. The camera's claim is real, live, un-hidden and exactly
    /// where the user's finger landed — it is simply buried. A Light Table tap must not respect it.
    func test_surfaceScope_aCameraClaimDoesNotBindALightTableTap() {
        let claims = [
            ChromeTouchClaim(label: "floatingToolsGlass.expandedToolbar", // the CAMERA pill, buried but claiming
                             rect: CGRect(x: 0, y: 600, width: 402, height: 64),
                             surface: .camera),
        ]
        XCTAssertNil(ChromeTouchClaims.claim(at: CGPoint(x: 200, y: 630), in: claims, askedBy: .lightTable),
                     "the camera's toolbar is not on screen — its claim must not swallow the picture")
        XCTAssertNotNil(ChromeTouchClaims.claim(at: CGPoint(x: 200, y: 630), in: claims, askedBy: .camera),
                        "and on the camera itself the very same claim is still owed the tap")
    }

    /// The Light Table's own chrome still binds, which is the half that must survive: this is C24 working.
    func test_surfaceScope_theLightTablesOwnChromeStillBinds() {
        let claims = [ChromeTouchClaim(label: "loupe.transport.video",
                                       rect: CGRect(x: 40, y: 700, width: 320, height: 54),
                                       surface: .lightTable)]
        XCTAssertEqual(ChromeTouchClaims.claim(at: CGPoint(x: 200, y: 720), in: claims, askedBy: .lightTable)?.label,
                       "loupe.transport.video")
    }

    /// `.anySurface` is the wildcard on BOTH sides, and both directions matter. Chrome drawn ABOVE every room —
    /// the ring's edge beans float over the camera, the Stream and the Light Table — binds every asker; and an
    /// asker that has not declared a surface (an unstamped loupe rig) respects every claim, which is the fail-open
    /// direction that keeps C24b from ever making the picture MORE tappable than C24 left it.
    func test_surfaceScope_theWildcardBindsInBothDirections() {
        let bean = [ChromeTouchClaim(label: "floatingToolsGlass.ringBean",
                                     rect: CGRect(x: 360, y: 400, width: 42, height: 90),
                                     surface: .anySurface)]
        XCTAssertNotNil(ChromeTouchClaims.claim(at: CGPoint(x: 380, y: 440), in: bean, askedBy: .lightTable),
                        "a bean drawn over the Light Table owns its own tap")

        let camera = [ChromeTouchClaim(label: "camera.pill", rect: CGRect(x: 0, y: 0, width: 402, height: 64),
                                       surface: .camera)]
        XCTAssertNotNil(ChromeTouchClaims.claim(at: CGPoint(x: 200, y: 30), in: camera, askedBy: .anySurface),
                        "an unstamped asker respects everything — C24b can only ever refuse, never over-swallow")
    }

    /// The scope is a filter on TOP of the geometry, never a substitute for it: a matching surface still has to be
    /// under the finger. Stated because a scope check written in the wrong place would happily claim the whole
    /// screen for the right room.
    func test_surfaceScope_doesNotWidenAClaimBeyondItsRect() {
        let claims = [ChromeTouchClaim(label: "loupe.brushSize",
                                       rect: CGRect(x: 100, y: 700, width: 200, height: 44),
                                       surface: .lightTable)]
        XCTAssertNil(ChromeTouchClaims.claim(at: CGPoint(x: 200, y: 400), in: claims, askedBy: .lightTable),
                     "where nothing is drawn the tap is still the photo's — the corollary outlives the scope")
    }

    /// THE STAMP, THROUGH REAL SWIFTUI. `View.chromeTouchSurface(_:)` must reach the plate a shared modifier
    /// plants several layers down, or the whole scope is decorative. Asserted on the rendered tree rather than on
    /// the environment value, because the value being right and the plate reading it are different facts.
    @MainActor
    func test_chromeTouchSurface_stampsThePlatesPlantedBeneathIt() {
        let (window, claims, centre) = hostedClaims(
            Color.clear
                .frame(width: 220, height: 46)
                .floatingToolsGlassChrome(Capsule(), surface: .expandedToolbar)
                .chromeTouchSurface(.camera)
        )
        defer { _ = window }
        XCTAssertEqual(claims.first(where: { $0.rect.contains(centre) })?.surface, .camera,
                       "a plate inherits the surface stamped above it")
    }

    /// THE COMPOSITION CENSUS FOR C24b — the real camera pill and a real Light Table plate, mounted in ONE window
    /// exactly as `RingNavShell` mounts them, overlapping on purpose.
    ///
    /// This is the C8 lesson applied to the surface scope: the pure tests above prove the routing rule, but only a
    /// rendered tree can prove that the real pill's claims actually carry `.camera` all the way down through
    /// `floatingToolsGlassChrome`, `floatingToolbarSwallowsTouches` and every nested cluster. A Light Table ask
    /// must see the table's plate and NOT one claim of the camera's.
    @MainActor
    func test_composition_aMountedCameraPillClaimsNothingOnTheLightTable() {
        let host = UIHostingController(rootView: ZStack {
            // The camera, stamped as it stamps itself — mounted but covered, exactly the ring's arrangement.
            makeChromePill(collapsed: false)
                .chromeTouchSurface(.camera)
            // The Light Table over it, with a real claiming plate of its own.
            Color.clear
                .frame(width: 300, height: 60)
                .floatingToolsGlassChrome(Capsule(), surface: .expandedToolbar)
                .chromeTouchSurface(.lightTable)
        })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        defer { _ = window }

        let census = ChromeTouchClaimRegistry.claims(in: window)
        let cameraClaims = census.filter { $0.surface == .camera }
        let tableClaims = census.filter { $0.surface == .lightTable }
        XCTAssertFalse(cameraClaims.isEmpty,
                       "the camera pill really is mounted and claiming — otherwise this test proves nothing")
        XCTAssertFalse(tableClaims.isEmpty, "and so is the Light Table's own chrome")

        for claim in cameraClaims {
            let inside = CGPoint(x: claim.rect.midX, y: claim.rect.midY)
            let answered = ChromeTouchClaimRegistry.claim(at: inside, in: window, askedBy: .lightTable)
            XCTAssertNotEqual(answered?.surface, .camera,
                              "a Light Table tap must never be answered by a camera claim (\(claim.label))")
        }
        for claim in tableClaims {
            let inside = CGPoint(x: claim.rect.midX, y: claim.rect.midY)
            XCTAssertEqual(ChromeTouchClaimRegistry.claim(at: inside, in: window, askedBy: .lightTable)?.surface,
                           .lightTable,
                           "and the table's own chrome must still own its taps — C24 unbroken")
        }
    }

    // MARK: - 3c. The mount decision (the camera's chrome must not exist while another surface is up)

    /// LAYER 1, AS A TEST. Geometry cannot see this — the pill was in the right place, with the right rect, for
    /// the wrong surface — so what is pinned is the MOUNT decision itself.
    func test_viewfinderChrome_isMountedOnlyWhenTheCameraIsTheSurfaceOnScreen() {
        XCTAssertTrue(ViewfinderChromeMount.showsFloatingChrome(isTheSurfaceOnScreen: true,
                                                                showsInPlaceReview: false),
                      "the camera is up and reviewing nothing — its toolbar belongs on screen")
        XCTAssertFalse(ViewfinderChromeMount.showsFloatingChrome(isTheSurfaceOnScreen: false,
                                                                 showsInPlaceReview: false),
                       "THE DEFECT: the ring is showing another surface and never sets showReview, so this is the "
                       + "case that left a claiming toolbar mounted under the Light Table")
        XCTAssertFalse(ViewfinderChromeMount.showsFloatingChrome(isTheSurfaceOnScreen: true,
                                                                 showsInPlaceReview: true),
                       "the in-place Light Table still hides the camera's toolbar (the -LoupeDiagnostic path)")
        XCTAssertFalse(ViewfinderChromeMount.showsFloatingChrome(isTheSurfaceOnScreen: false,
                                                                 showsInPlaceReview: true))
    }

    // MARK: - 4. The structural guarantees (the two shared modifiers PLANT the claim)

    /// GUARANTEE 1 — you cannot paint the floating-tools material without owning the taps that land on it. This
    /// is the whole answer to "registration is a thing someone has to remember": the remembering is now the same
    /// act as the drawing.
    @MainActor
    func test_floatingToolsGlassChrome_plantsAClaimOverTheSurfaceItPaints() {
        let box = CGSize(width: 220, height: 46)
        let (window, claims, centre) = hosted(
            Color.clear
                .frame(width: box.width, height: box.height)
                .floatingToolsGlassChrome(Capsule(), surface: .expandedToolbar)
        )
        defer { _ = window }
        XCTAssertEqual(claims.count, 1, "glass without a claim is the C24 leak, restored")
        XCTAssertTrue(covers(claims, centre),
                      "the claim must cover the glass the modifier just painted")
        XCTAssertEqual(claims.first?.size.width ?? 0, box.width, accuracy: 0.5)
        XCTAssertEqual(claims.first?.size.height ?? 0, box.height, accuracy: 0.5)
    }

    /// GUARANTEE 2 — the cluster swallow. Every floating-toolbar cluster already applies this to own its glass
    /// and padding in SwiftUI's hit-test graph; since C24 the same call also owns them in the loupe's
    /// window-level graph, which is the one that was leaking.
    @MainActor
    func test_floatingToolbarSwallowsTouches_plantsAClaimOverTheWholeCluster() {
        let (window, claims, centre) = hosted(
            Color.clear
                .frame(width: 260, height: 60)
                .floatingToolbarSwallowsTouches()
        )
        defer { _ = window }
        XCTAssertEqual(claims.count, 1)
        XCTAssertTrue(covers(claims, centre))
        XCTAssertTrue(covers(claims, CGPoint(x: centre.x - 125, y: centre.y)),
                      "the claim spans the FULL laid-out bounds, not just the chips inside it")
    }

    /// GUARANTEE 3 — THE COROLLARY, END TO END, THROUGH SWIFTUI. A glass surface hidden by `.opacity(0)` (the
    /// exact shape `RingNavShell`'s inactive edge handles use — mounted always, faded out, `allowsHitTesting`
    /// off) must claim NOTHING, or an invisible bean would swallow a strip of loupe taps at the screen edge.
    ///
    /// This is the case the mechanism could most plausibly have got wrong, so it is asserted through the real
    /// SwiftUI plumbing rather than reasoned about: `.opacity(0)` lands as `alpha = 0` on an intermediate
    /// `_UIInheritedView` above the planted claim, which is precisely what the claim's ancestor walk looks for.
    @MainActor
    func test_anInvisibleGlassSurfaceClaimsNothing() {
        let (window, claims, _) = hosted(
            Color.clear
                .frame(width: 200, height: 50)
                .floatingToolsGlassChrome(Capsule(), surface: .ringBean)
                .opacity(0)
                .allowsHitTesting(false)
        )
        defer { _ = window }
        XCTAssertTrue(claims.isEmpty,
                      "a surface you cannot see owns nothing — where nothing is DRAWN the tap is the photo's")
    }

    // MARK: - 5. The composition census (each real surface, mounted and walked)

    /// THE FLOATING TOOLBAR ITSELF, in both rest states. Weaker than the per-surface assertions below by
    /// necessity — the bar floats at a persisted rest and its scrim / hints only exist mid-interaction — but it
    /// proves the mounted pill registers real, non-degenerate claims rather than none.
    @MainActor
    func test_floatingToolPill_registersLiveClaimsCollapsedAndExpanded() {
        for collapsed in [true, false] {
            let (window, claims, _) = hosted(makeChromePill(collapsed: collapsed))
            defer { _ = window }
            XCTAssertGreaterThanOrEqual(claims.count, 2,
                                        "collapsed=\(collapsed): the glass AND the cluster swallow each claim")
            for rect in claims {
                XCTAssertFalse(rect.isNull)
                XCTAssertGreaterThan(rect.width, 0)
                XCTAssertGreaterThan(rect.height, 0)
            }
        }
    }

    /// THE TOOL CARD — its scrim washes the whole picture and its slab covers the bottom. Both are drawn, so both
    /// own their taps: dismissing the card must not also place a mask where the finger landed.
    @MainActor
    func test_toolCard_claimsItsScrimAndItsSlab() {
        let (window, claims, _) = hosted(
            ToolCard(surface: .lightTable(inspecting: true, zoom: 1, fitZoom: 1),
                     tools: [],
                     armedActionID: nil,
                     armProgress: 0,
                     reduceMotion: false,
                     onToggleTap: { _ in },
                     onActionTap: { _ in },
                     onDismiss: {})
        )
        defer { _ = window }
        XCTAssertTrue(covers(claims, CGPoint(x: 195, y: 200)), "the scrim owns a tap high over the picture")
        XCTAssertTrue(covers(claims, CGPoint(x: 195, y: 800)), "the card slab owns a tap on itself")
    }

    /// THE ACTION TILE — mounted in the card AND, free-floating over the picture, as the loupe's remove-person
    /// arm-confirm ring. Arming or confirming a removal must not also edit the photo under the tile.
    @MainActor
    func test_actionTile_claimsItsOwnBox() {
        let tool = PillTool(id: "test.remove", glyph: "person.slash", label: "Remove",
                            kind: .action, activate: {})
        let (window, claims, centre) = hosted(
            ActionTile(tool: tool, isArmed: false, armProgress: 0, reduceMotion: false, onTap: {})
        )
        defer { _ = window }
        XCTAssertTrue(covers(claims, centre))
    }

    /// A CASCADE ROW (the brush sub-menu). It draws no plate of its own inside the pill, but it claims per row so
    /// the rule travels with the component rather than with whoever remembers to wrap it.
    @MainActor
    func test_brushSubMenu_claimsItsRow() {
        let (window, claims, centre) = hosted(
            BrushSubMenu(armed: false, caption: "Refine focus", modeID: "dof", onTap: {})
        )
        defer { _ = window }
        XCTAssertTrue(covers(claims, centre))
    }

    /// THE MULTI-LEVEL CASCADE — its rows, and the transient toast that floats BELOW them, outside the pill's
    /// clip and straight onto the picture.
    @MainActor
    func test_multiLevelSelectBar_claimsItsRows() {
        let root = MultiLevelSelectNode<Int>(id: "root", label: "root", children: [
            MultiLevelSelectNode<Int>(id: "a", label: "A", value: 1),
            MultiLevelSelectNode<Int>(id: "b", label: "B", value: 2),
        ])
        var model = MultiLevelSelectModel<Int>(root: root)
        let binding = Binding(get: { model }, set: { model = $0 })
        let (window, claims, _) = hosted(
            MultiLevelSelectBar(model: binding, isOpen: true,
                                chipContent: { _ in Circle().fill(Color.white) },
                                onSelect: { _ in }, onCommit: { _ in })
        )
        defer { _ = window }
        XCTAssertFalse(claims.isEmpty, "an open cascade row must own its taps")
    }

    /// KNOWN LEAK #2 — THE LOUPE'S PLAY/SCRUB TRANSPORT, both halves.
    ///
    /// This row used to sit in a reserved strip strictly BELOW the picture, where a tap could not reach the photo
    /// at all. Since the screen-bottom stack it OVERLAYS the picture (65pt of overlap measured on a 9:16 seed)
    /// and it had no swallow of any kind, so a tap on the scrubber or play/pause also placed a manual mask —
    /// or deselected, or selected a marker, or opened the identity menu.
    @MainActor
    func test_loupeTransportRows_claimTheirCapsule() {
        // Both rows carry AN4 Part 2's three-state sound glyph, so both need a resolved state and a toggle. Which
        // state is irrelevant to the claim — the glyph is a fixed 34pt frame in every one of them, so the capsule
        // is the same size — and `.unknown` (the honest "we have not probed the asset yet") stands in.
        // A59 — one control now, in two modes. Both modes are still hosted separately here because they claim
        // under DIFFERENT ids ("loupe.transport.live" / "loupe.transport.video"), and a claim that silently
        // stopped being registered for one of them is exactly what this test exists to catch.
        let live = hosted(LoupeTransportControls(controller: EmbeddedRenderMovieController(),
                                                 soundState: .unknown,
                                                 onToggleSound: {},
                                                 keyPhoto: .init(currentTimeSeconds: nil,
                                                                 isFullResShutter: true,
                                                                 onScrubEnded: { _ in })))
        defer { _ = live.window }
        XCTAssertTrue(covers(live.claims, live.contentCentre),
                      "the Live key-photo scrub capsule must own its taps")

        let video = hosted(LoupeTransportControls(controller: EmbeddedRenderMovieController(),
                                                         soundState: .unknown,
                                                         onToggleSound: {}))
        defer { _ = video.window }
        XCTAssertTrue(covers(video.claims, video.contentCentre),
                      "the video transport capsule must own its taps")
    }

    /// The transient key-photo prompt that hangs above the transport row.
    @MainActor
    func test_keyPhotoPrompt_claimsItsCapsule() {
        let (window, claims, centre) = hosted(LoupeKeyPhotoPromptView(onMakeKeyPhoto: {}, onReset: {}))
        defer { _ = window }
        XCTAssertTrue(covers(claims, centre))
    }

    /// The armed-consequence cue. It is INERT to SwiftUI on purpose (the confirming tap belongs to the tile), and
    /// inert has to mean inert — not "inert in SwiftUI and an editing tap in the loupe".
    @MainActor
    func test_armedConsequenceCue_claimsItsCapsuleEvenThoughItIsInert() {
        let (window, claims, centre) = hosted(PillArmedCueCapsule(text: "Tap again to remove Alex"))
        defer { _ = window }
        XCTAssertTrue(covers(claims, centre))
    }

    // MARK: - helpers

    /// Host `root` in a real window, lay it out, and return every LIVE claim rect in window coordinates plus the
    /// point a content-sized root actually lands on.
    ///
    /// `contentCentre` is the SAFE-AREA centre, not the window centre. SwiftUI centres a content-sized root view
    /// inside the hosting controller's safe area, so on a 390x844 host with a ~54pt top inset the plate sits at
    /// y≈449, not 422 — asserting the window centre would fail for a correct claim. Reading the same guide the
    /// layout used keeps the assertion about OWNERSHIP rather than about the harness's arithmetic.
    ///
    /// The window is returned (not discarded) because the claims deregister the moment their views leave it —
    /// which is the mechanism working, and would otherwise make every assertion below vacuously pass on nothing.
    @MainActor
    private func hosted<V: View>(
        _ root: V,
        size: CGSize = CGSize(width: 390, height: 844)
    ) -> (window: UIWindow, claims: [CGRect], contentCentre: CGPoint) {
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let safe = host.view.safeAreaLayoutGuide.layoutFrame
        let centre = host.view.convert(CGPoint(x: safe.midX, y: safe.midY), to: window)
        let claims = ChromeTouchClaimRegistry.claims(in: window).map(\.rect)
        return (window, claims, centre)
    }

    /// Same host, but returning the FULL claims (surface included) rather than bare rects — used by the C24b
    /// stamp test, which is about which surface a plate claims as, not about where it lands.
    @MainActor
    private func hostedClaims<V: View>(
        _ root: V,
        size: CGSize = CGSize(width: 390, height: 844)
    ) -> (window: UIWindow, claims: [ChromeTouchClaim], contentCentre: CGPoint) {
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let safe = host.view.safeAreaLayoutGuide.layoutFrame
        let centre = host.view.convert(CGPoint(x: safe.midX, y: safe.midY), to: window)
        return (window, ChromeTouchClaimRegistry.claims(in: window), centre)
    }

    private func covers(_ claims: [CGRect], _ point: CGPoint) -> Bool {
        claims.contains { !$0.isNull && !$0.isEmpty && $0.contains(point) }
    }

    /// A real chrome-path pill, mirroring `PillCompositionTests.makeChromePill` so the census exercises the same
    /// composition the glass tests there do.
    @MainActor
    private func makeChromePill(collapsed: Bool) -> FloatingToolPill {
        var mode = CaptureMode.photo
        let format = CaptureFormatSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let chrome = PillChromeBuilders.viewfinder(
            captureMode: mode,
            formatSettings: format,
            micEnabled: { true },
            onMicToggle: {},
            onSelectMode: { mode = $0 }
        )
        return FloatingToolPill(
            surface: .viewfinder,
            tools: [],
            safeFrame: CGRect(x: 0, y: 0, width: 390, height: 844),
            coordinateSpaceName: "pill.claim.host",
            restFor: { _, _ in PillRest(anchorUnit: CGPoint(x: 0.5, y: 0.82), edge: .top) },
            onRestChanged: { _, _, _ in },
            systemControls: PillSystemControls(
                clicksCount: 0,
                clicksIsEmpty: true,
                isOffline: false,
                owedCount: 0,
                owedIsStale: false,
                myClickAccessibilityLabel: "My Clicks",
                onMyClick: {},
                onSettings: {}
            ),
            collapsedFor: { _ in collapsed },
            onCollapsedChanged: { _, _ in },
            chrome: chrome,
            composeEnv: PillComposeEnv(surface: .viewfinder, mode: "photo")
        )
    }
}
