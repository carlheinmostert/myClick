// MyClick/Review/LightTable/ChromeTouchClaim.swift
//
// THE TOUCH CLAIM — "if it is drawn, the tap belongs to it" (C24, Carl 2026-07-27).
//
// THE RULE, verbatim: "If I tap any surface owned by the FT, the tap belongs to the FT. Whether or not the FT
// surface must be closed depends on what exactly was tapped. The point is that the background should never
// receive the tap. There is no such thing ever in this (or any) app which requires taps to target hidden
// surfaces."
//
// AND ITS COROLLARY, which is equally load-bearing and is device-approved (C-T11): WHERE NOTHING IS DRAWN, THE
// TAP CORRECTLY REACHES THE PHOTO. The transparent gaps between the Lens band's labels pass through by design so
// a face at the bottom of the picture stays tappable. Swallow where something is visible; pass through where
// nothing is. A claim is therefore always the DRAWN PLATE's own rect, never the generous box some layout put
// around it.
//
// WHY THIS FILE EXISTS AT ALL — the mechanism, not another patch.
//
// `LoupeTapCatcher` is a WINDOW-LEVEL `UITapGestureRecognizer`. It observes every touch in the window, recognises
// SIMULTANEOUSLY with everything, and never hit-tests — that is exactly what makes it reliable (see its own file
// header: the hit-testable version killed pinch and lost most taps). The unavoidable consequence is that NO
// SwiftUI `contentShape`, `allowsHitTesting`, zIndex or overlay order can outrank it. A SwiftUI button on top of
// the loupe gets its tap AND the loupe gets the same tap: on device, "Apply focus" fired the FACE MARKER
// underneath it as well as the button.
//
// Until C24 the answer was per-surface: publish a PreferenceKey of rects, wire an `onPreferenceChange` in the
// host, thread the rects into `@State`, match coordinate spaces with the catcher's tracked view, and add a
// swallow branch to `handleCatcherTap` (`LightTableBandHitGate` is that shape, done once, for one surface). Five
// steps that someone has to REMEMBER, for every new surface, forever. Four separate leaks landed in one day.
// `FloatingToolbarHitChrome` even calls itself a "regression anchor" and its test asserts a `true` constant.
//
// SO THE CLAIM INVERTS THE WORK. A surface does not describe itself to the tap handler; it plants a marker in the
// view tree, and the CATCHER asks the marker. Concretely:
//
//   1. `ChromeTouchClaim` is a hit-TRANSPARENT `UIView` planted as a SwiftUI `.background`. It cannot steal a
//      touch (`isUserInteractionEnabled = false`, `hitTest` returns nil), so it can never repeat the K32 mistake
//      of a hit-testable overlay eating the loupe's pinch.
//   2. It registers itself with `ChromeTouchClaimRegistry` when it enters a window and deregisters when it
//      leaves — so mounting the surface registers it and unmounting deregisters it, with no host wiring.
//   3. Its rect is read LIVE, in window coordinates, at tap time (`convert(bounds, to: window)`). There is no
//      stored rect to go stale, no preference to forward, and no coordinate space to match — the surface can
//      move, animate, rotate or reflow and the claim follows it for free.
//   4. `LoupeTapCatcher.gestureRecognizerShouldBegin` refuses ANY recogniser — single tap, double tap, AND the
//      Live long-press — whose touch lands inside a live claim. Refusing at the GATE rather than inside a
//      handler is what makes this one mechanism instead of N swallow branches: nothing downstream has to know.
//
// WHAT MAKES REGISTRATION STRUCTURAL RATHER THAN REMEMBERED. The claim is folded into the two modifiers a
// floating-tools surface must ALREADY apply to look and behave like one:
//
//   - `View.floatingToolsGlassChrome(_:surface:)` (Theme.swift) — the shared frosted glass. You cannot paint the
//     toolbar's material without claiming its touches, because the material APPLIES the claim.
//   - `View.floatingToolbarSwallowsTouches()` (FloatingToolPill.swift) — the full-bounds swallow every chrome
//     cluster already applies. It now swallows at the WINDOW level too, which is what it always claimed to do.
//
// A surface that wears neither (a bespoke dark capsule — the loupe's transport row, the removal hint, the
// key-photo prompt) applies `View.claimsChromeTouches(_:)` directly on its own plate, one call, immediately after
// the `.background(...)` that paints it. That residue is deliberate and is covered by a COMPOSITION test
// (`ChromeTouchClaimTests`) that mounts each real surface in a `UIHostingController` and asserts a claim exists
// and covers what it paints — the C8 lesson applied: a pure-geometry test cannot see a composition fault, so the
// test renders the real view tree instead of re-deriving rectangles.

import SwiftUI
import UIKit

// MARK: - The pure decision

/// One claimed rect and the label that identifies it in the tap diagnostics.
struct ChromeTouchClaim: Equatable {
    /// Grep-friendly identity for `loupe-tap-diag.txt` — "toolbar.chrome.scrim", "loupe.transport", etc.
    let label: String
    /// The claimed rect, in WINDOW coordinates.
    let rect: CGRect
}

/// THE DECISION, pure: does a window-space point land on a drawn chrome surface?
///
/// Separated from the registry so the routing rule is provable without a view hierarchy, and so the empty /
/// degenerate cases are stated once. A `.null`, zero-width or zero-height rect never claims anything — a
/// surface that is mid-layout must not swallow the picture.
enum ChromeTouchClaims {
    static func claim(at point: CGPoint, in claims: [ChromeTouchClaim]) -> ChromeTouchClaim? {
        claims.first { claim in
            let r = claim.rect
            return !r.isNull && !r.isEmpty && r.width > 0 && r.height > 0 && r.contains(point)
        }
    }

    static func claims(_ point: CGPoint, in claims: [ChromeTouchClaim]) -> Bool {
        claim(at: point, in: claims) != nil
    }
}

// MARK: - The registry (live, weak, window-scoped)

/// Every mounted `ChromeTouchClaim`, held WEAKLY so an unmounted surface cannot keep claiming from the grave.
///
/// Main-thread only by construction: the only writers are `UIView.didMoveToWindow` callbacks and the only reader
/// is a `UIGestureRecognizerDelegate` callback, both of which UIKit delivers on main.
///
/// SCOPED BY WINDOW, not by surface. Only claims that live in the SAME window as the asking catcher count, so a
/// claim planted in some other window (a share sheet's, a Live Activity preview's) can never suppress a loupe
/// tap. There is deliberately no "which surface owns this" filter beyond that: the toolbar is a SINGLE mounted
/// instance shared by the strip and the loupe, so its claims are correct on both, and the loupe's own chrome only
/// exists while the loupe is open. (The one surface with TWO simultaneous copies — the Lens/Provenance control
/// band, drawn by the filmstrip AND by the loupe — is why the band keeps its own surface-scoped
/// `LightTableBandHitGate` instead of claiming here: a claim from the strip's copy would swallow loupe taps at
/// the strip's screen position. See that type's comment.)
enum ChromeTouchClaimRegistry {
    private static let live = NSHashTable<ChromeTouchClaimView>.weakObjects()

    static func register(_ view: ChromeTouchClaimView) {
        live.add(view)
    }

    static func unregister(_ view: ChromeTouchClaimView) {
        live.remove(view)
    }

    /// Every live claim in `window`, measured NOW. Nothing is cached: the rect a surface occupies is whatever
    /// UIKit says it occupies at the instant the finger lands.
    static func claims(in window: UIWindow) -> [ChromeTouchClaim] {
        live.allObjects.compactMap { $0.claim(in: window) }
    }

    /// The drawn chrome surface under `point` (window space), or nil when the point is over the picture.
    static func claim(at point: CGPoint, in window: UIWindow) -> ChromeTouchClaim? {
        ChromeTouchClaims.claim(at: point, in: claims(in: window))
    }

    /// Count of currently-registered claims — a cheap liveness read for tests and the device diagnostic.
    static var liveCount: Int { live.allObjects.count }
}

// MARK: - The planted marker

/// The hit-TRANSPARENT UIView a claiming surface plants in its own background.
///
/// It never intercepts a touch. `isUserInteractionEnabled = false` and `hitTest` returns nil, so UIKit's hit-test
/// walk cannot land on it and SwiftUI's gesture graph cannot lose a touch to it — the failure mode that killed
/// the loupe's pinch when a hit-testable overlay was tried (`LoupeTapCatcher`, K32), and the one that made the
/// retired `FloatingToolPillHitTests` plate probe untestable. Its ONLY jobs are to exist where its surface paints
/// and to hand back that rect in window coordinates.
final class ChromeTouchClaimView: UIView {
    /// Identity for the tap log. `var` because SwiftUI reuses a representable's view across updates.
    var claimLabel: String

    init(label: String) {
        claimLabel = label
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isAccessibilityElement = false
        accessibilityIdentifier = "chrome.touch.claim"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// NEVER a hit target — see the type comment. This is belt-and-braces on top of
    /// `isUserInteractionEnabled = false`; both must hold, because the claim is planted inside live gesture
    /// graphs (the pill's drag, the loupe's pinch) that a stray hit target would starve.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    /// Mounting IS registration; unmounting IS deregistration. This is the whole reason the mechanism needs no
    /// host wiring: SwiftUI already mounts and unmounts these surfaces with `if` conditions, and the claim rides
    /// that lifecycle exactly.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            ChromeTouchClaimRegistry.register(self)
        } else {
            ChromeTouchClaimRegistry.unregister(self)
        }
    }

    /// This claim's rect in `window`'s coordinates, or nil when it is not eligible to claim anything.
    ///
    /// Refuses when: it lives in a different window (see the registry's window scoping); it or any ancestor is
    /// hidden or fully transparent (a surface you cannot see must not swallow — the corollary); or it has not
    /// laid out yet (a degenerate rect mid-layout would claim a stray pixel, or worse, the origin).
    func claim(in window: UIWindow) -> ChromeTouchClaim? {
        guard let ownWindow = self.window, ownWindow === window else { return nil }
        guard isVisibleInHierarchy, bounds.width > 0.5, bounds.height > 0.5 else { return nil }
        return ChromeTouchClaim(label: claimLabel, rect: convert(bounds, to: window))
    }

    /// Walks the superview chain: any hidden or fully-transparent ancestor makes this claim invisible, and an
    /// invisible surface owns nothing. (SwiftUI unmounts most chrome outright, which `didMoveToWindow` already
    /// handles; this covers the cases it dims instead.)
    private var isVisibleInHierarchy: Bool {
        var node: UIView? = self
        while let current = node {
            if current.isHidden || current.alpha <= 0.01 { return false }
            node = current.superview
        }
        return true
    }
}

// MARK: - The SwiftUI seam

/// Plants a `ChromeTouchClaimView` behind the surface it is applied to. Sized by SwiftUI to the view it backs,
/// so the claim is the DRAWN PLATE's rect — which is why every call site applies it directly after the
/// `.background(...)` that paints the plate, and never around the padding or the positioning frame that happens
/// to enclose it.
struct ChromeTouchClaimPlate: UIViewRepresentable {
    let label: String

    func makeUIView(context: Context) -> ChromeTouchClaimView {
        ChromeTouchClaimView(label: label)
    }

    func updateUIView(_ uiView: ChromeTouchClaimView, context: Context) {
        uiView.claimLabel = label
    }
}

extension View {
    /// CLAIM THIS SURFACE'S TOUCHES — the one call that makes a drawn surface own every tap that lands on it,
    /// including the ones the loupe's window-level observer would otherwise also route to the photo.
    ///
    /// Apply it to the DRAWN PLATE (right after the `.background(...)`/material that paints it), not to a
    /// full-width wrapper: the corollary is that transparent space still belongs to the picture.
    ///
    /// - Parameters:
    ///   - label: grep identity for `loupe-tap-diag.txt` when this surface swallows a tap.
    ///   - enabled: false plants nothing, for a surface that is drawn but deliberately inert to this rule.
    func claimsChromeTouches(_ label: String, enabled: Bool = true) -> some View {
        background {
            if enabled {
                ChromeTouchClaimPlate(label: label)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - The loupe's admission decision (why a window-level tap is, or is not, the loupe's)

/// WHETHER `LoupeTapCatcher` MAY OBSERVE A TOUCH — pure, so the routing rule is provable without a window.
///
/// This is the loupe's single admission gate, in one place and in priority order. It replaced three inline
/// `guard`s inside `gestureRecognizerShouldBegin`; naming each refusal is what lets the device log say WHY a tap
/// did nothing, which is the question every one of these leaks was hard to answer.
enum LoupeTapAdmission {
    enum Verdict: Equatable {
        /// The touch is the loupe's — route it.
        case observe
        /// A sheet / dialog / alert owns the glass (X29).
        case refuseModal
        /// The touch landed on a DRAWN chrome surface, which owns it (C24). Carries the claim's label.
        case refuseChrome(String)
        /// The touch landed outside the loupe's tracked bounds — the pill, the strip, off-glass.
        case refuseOutsideLoupe
    }

    /// - Parameters:
    ///   - point: the touch in the tracked view's own space (loupe space).
    ///   - bounds: the tracked view's bounds.
    ///   - modalPresented: `LightTableOverlayHitGate.windowHasPresentedModal`.
    ///   - chromeClaim: the drawn chrome surface under the touch, if any (window space — resolved by the caller,
    ///     because the two spaces differ and only the caller has the window).
    static func verdict(point: CGPoint,
                        bounds: CGRect,
                        modalPresented: Bool,
                        chromeClaim: ChromeTouchClaim?) -> Verdict {
        // MODAL FIRST. A presented sheet sits above everything including chrome, so its verdict outranks a claim.
        if modalPresented { return .refuseModal }
        // CHROME SECOND, and BEFORE the bounds test on purpose: the tracked view fills the whole glass, so every
        // toolbar surface is inside it. Testing bounds first would answer "yes, the loupe's" for every pill tap.
        if let chromeClaim { return .refuseChrome(chromeClaim.label) }
        guard bounds.contains(point) else { return .refuseOutsideLoupe }
        return .observe
    }
}
