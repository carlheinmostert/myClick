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
//
// ─────────────────────────────────────────────────────────────────────────────────────────────────────────────
// C24b — DRAWN IS NOT THE SAME AS ON SCREEN. The hole C24 left, and the second half of the rule.
//
// C24 shipped with a stated invariant that was FALSE at app level: "the toolbar is a SINGLE mounted instance
// shared by the strip and the loupe". It is not. `RingNavShell` keeps `ViewfinderView` mounted as the always-
// present base layer (the camera warms up there and must not be torn down on every cross), and the CAMERA has its
// own `FloatingToolPill`. So while the Light Table owns the glass there are TWO toolbars mounted in one window:
// the Light Table's, which is visible, and the camera's, which is buried under a full-screen surface. Both
// planted claims; the registry filtered by WINDOW only; so the buried one was honoured. Device-proven in the
// production ring: a full-width DEAD BAND sat at the camera pill's rest position, over the Light Table's picture,
// and DRAGGING THE CAMERA PILL MOVED THE DEAD BAND WITH IT. The pill's rest is persisted, so it was a permanent,
// silent hole that killed mask placement, marker selection, the identity menu, the K31 handles and double-tap
// exit inside that rectangle.
//
// The visibility walk C24 already had (hidden / alpha / whole ancestor chain) cannot see this: a covered view is
// not hidden and not transparent, it is simply UNDERNEATH something. Answering "is this pixel actually visible?"
// from UIKit means occlusion testing — walking every sibling above, resolving opacity, transforms, masks and
// blend modes on each — which is expensive per tap and fragile enough that its own bugs would leak taps. So the
// registry does not GUESS. It is TOLD, once, by each surface:
//
//   * `View.chromeTouchSurface(_:)` stamps a whole subtree with the surface it belongs to. It is applied at the
//     ROOT OF EACH SURFACE'S OWN BODY — `ViewfinderView` stamps `.camera`, `LightTableView` stamps `.lightTable`,
//     `StreamView` stamps `.stream` — so the stamp travels with the surface no matter which shell mounts it, and
//     nesting resolves correctly (the in-place Light Table mounted INSIDE `ViewfinderView` re-stamps itself
//     `.lightTable`, and the nearest stamp wins).
//   * The ASKER declares its own surface the same way. `LoupeTapCatcher` reads `\.chromeTouchSurface` from where
//     it is mounted, so it asks as the Light Table because it IS in the Light Table — no hardcoded constant and,
//     crucially, NO GLOBAL "which surface is active" to keep in step with the shell.
//   * A claim is honoured when it is `.anySurface` (chrome drawn ABOVE whichever surface is showing — the ring's
//     edge beans) or when it matches the asker's surface. The camera pill's `.camera` claim is therefore refused
//     for a Light Table tap on the geometry alone, whether or not it happens to be mounted.
//
// FAIL-OPEN, DELIBERATELY. Both sides default to `.anySurface`, so an unstamped surface or an unstamped asker
// behaves exactly as it did at C24 — every claim honoured. The scope can only ever REFUSE to swallow, never start
// swallowing something new, which keeps it on the safe side of the corollary: a wrong scope can at worst restore
// the old leak, it can never make the picture untappable.
//
// AND THE SCOPE IS THE SECOND LINE, NOT THE FIRST. The camera's pill has no business being mounted under another
// surface at all, and `ViewfinderView` now unmounts its floating chrome when it is not the surface on screen
// (`ViewfinderChromeMount`). Fixing only the mount would leave the registry willing to honour any stale claim;
// fixing only the registry would leave a toolbar mounted that should not be. Both, because either alone leaves
// the trap.

import SwiftUI
import UIKit

// MARK: - Which surface a claim (or an asker) belongs to

/// THE SURFACE A DRAWN PLATE — or a tap observer — BELONGS TO (C24b).
///
/// Deliberately COARSE: these are the app's full-screen rooms, the same three the ring crosses between, plus the
/// wildcard for chrome that is drawn OVER whichever room is showing. It is not a z-order and it is not an
/// occlusion test; it answers only "whose surface is this drawn on", which is the one question a view can answer
/// about itself without inspecting everything above it.
enum ChromeTouchSurface: Equatable {
    /// Drawn above every surface, or unstamped. Always honoured, by any asker — the fail-open default that keeps
    /// an un-adopted host behaving exactly as it did at C24. The ring's edge beans are genuinely this: they float
    /// over the camera, the Stream AND the Light Table, so a bean tap must be swallowed on all three.
    case anySurface
    /// `ViewfinderView` — the camera. Stays MOUNTED under the ring's overlay surfaces (camera warm-up), which is
    /// exactly why its claims must not be honoured by a Light Table tap.
    case camera
    /// `StreamView`.
    case stream
    /// `LightTableView`, wherever it is mounted — as the ring's right-hand surface or in place inside the
    /// viewfinder (the `-LoupeDiagnostic` path). The loupe's tap observer asks as this surface.
    case lightTable
}

// MARK: - The pure decision

/// One claimed rect, the surface that drew it, and the label that identifies it in the tap diagnostics.
struct ChromeTouchClaim: Equatable {
    /// Grep-friendly identity for `loupe-tap-diag.txt` — "toolbar.chrome.scrim", "loupe.transport", etc.
    let label: String
    /// The claimed rect, in WINDOW coordinates.
    let rect: CGRect
    /// The surface this plate was drawn on (C24b). Defaults to `.anySurface` so an unstamped plate — and every
    /// test that only cares about geometry — behaves exactly as it did at C24.
    var surface: ChromeTouchSurface = .anySurface
}

/// THE DECISION, pure: does a window-space point land on a drawn chrome surface that the ASKER must respect?
///
/// Separated from the registry so the routing rule is provable without a view hierarchy, and so the empty /
/// degenerate cases are stated once. A `.null`, zero-width or zero-height rect never claims anything — a
/// surface that is mid-layout must not swallow the picture.
enum ChromeTouchClaims {
    /// C24b — WHETHER A CLAIM FROM `claimSurface` BINDS AN OBSERVER ON `askerSurface`.
    ///
    /// Wildcard on either side means yes, which is what makes the scope fail-open: chrome drawn above every
    /// surface (`.anySurface`) binds everyone, and an asker that has not declared a surface respects everyone.
    /// Otherwise the two must be the SAME room — the camera's toolbar cannot bind a Light Table tap, however
    /// mounted, positioned or persisted it happens to be.
    static func honours(claimSurface: ChromeTouchSurface, askerSurface: ChromeTouchSurface) -> Bool {
        claimSurface == .anySurface || askerSurface == .anySurface || claimSurface == askerSurface
    }

    /// - Parameter askerSurface: the surface the tap observer itself lives on. `.anySurface` (the default)
    ///   respects every claim, so existing callers and pure-geometry tests are unchanged by C24b.
    static func claim(at point: CGPoint,
                      in claims: [ChromeTouchClaim],
                      askedBy askerSurface: ChromeTouchSurface = .anySurface) -> ChromeTouchClaim? {
        claims.first { claim in
            guard honours(claimSurface: claim.surface, askerSurface: askerSurface) else { return false }
            let r = claim.rect
            return !r.isNull && !r.isEmpty && r.width > 0 && r.height > 0 && r.contains(point)
        }
    }

    static func claims(_ point: CGPoint,
                       in claims: [ChromeTouchClaim],
                       askedBy askerSurface: ChromeTouchSurface = .anySurface) -> Bool {
        claim(at: point, in: claims, askedBy: askerSurface) != nil
    }
}

// MARK: - The registry (live, weak, window- and surface-scoped)

/// Every mounted `ChromeTouchClaim`, held WEAKLY so an unmounted surface cannot keep claiming from the grave.
///
/// Main-thread only by construction: the only writers are `UIView.didMoveToWindow` callbacks and the only reader
/// is a `UIGestureRecognizerDelegate` callback, both of which UIKit delivers on main.
///
/// SCOPED BY WINDOW **AND BY SURFACE** — and the surface half is not optional (C24b).
///
/// THE WINDOW SCOPE. Only claims that live in the SAME window as the asking observer count, so a claim planted in
/// some other window (a share sheet's, a Live Activity preview's) can never suppress a loupe tap.
///
/// THE SURFACE SCOPE, and the invariant it replaced. C24 stated that no "which surface owns this" filter was
/// needed because "the toolbar is a SINGLE mounted instance shared by the strip and the loupe". THAT WAS FALSE AT
/// APP LEVEL and it shipped a permanent dead band over the Light Table's picture: `RingNavShell` keeps
/// `ViewfinderView` mounted as the always-present base layer, so the CAMERA's floating toolbar — a second,
/// separate pill at its own persisted rest position — stayed mounted and claiming underneath the Light Table.
/// Window scoping cannot tell those two apart; they are in the same window. So a claim now carries the surface it
/// was drawn on and an asker declares the surface it observes, and only claims from the asker's own surface (or
/// the surface-agnostic `.anySurface` chrome drawn above all of them) bind it. See this file's C24b header for
/// why the registry is TOLD rather than left to work out visibility for itself.
///
/// The correct statement of the C24 invariant, for the record: the LIGHT TABLE's toolbar is a single mounted
/// instance shared by the strip and the loupe, so its claims are correct on both — but the APP mounts more than
/// one toolbar at a time, and the others belong to other surfaces.
///
/// (The one surface with TWO simultaneous copies WITHIN the Light Table — the Lens/Provenance control band, drawn
/// by the filmstrip AND by the loupe — still keeps its own `LightTableBandHitGate` rather than claiming here: the
/// surface scope is per-ROOM, not per-copy, so the strip's copy and the loupe's copy are both `.lightTable` and a
/// claim from the strip's would still swallow loupe taps at the strip's screen position. See that type's comment.)
enum ChromeTouchClaimRegistry {
    private static let live = NSHashTable<ChromeTouchClaimView>.weakObjects()

    static func register(_ view: ChromeTouchClaimView) {
        live.add(view)
    }

    static func unregister(_ view: ChromeTouchClaimView) {
        live.remove(view)
    }

    /// Every live claim in `window`, measured NOW. Nothing is cached: the rect a surface occupies is whatever
    /// UIKit says it occupies at the instant the finger lands. Eligibility (same window, visible, laid out) is
    /// decided per view; the SURFACE scope is applied by `claim(at:in:askedBy:)`, so this stays the honest census
    /// of what is currently drawn and the diagnostics can name a claim that was seen but not honoured.
    static func claims(in window: UIWindow) -> [ChromeTouchClaim] {
        live.allObjects.compactMap { $0.claim(in: window) }
    }

    /// The drawn chrome surface under `point` (window space) that binds an observer on `askerSurface`, or nil
    /// when the point is over the picture — or over chrome belonging to some OTHER surface (C24b).
    static func claim(at point: CGPoint,
                      in window: UIWindow,
                      askedBy askerSurface: ChromeTouchSurface = .anySurface) -> ChromeTouchClaim? {
        ChromeTouchClaims.claim(at: point, in: claims(in: window), askedBy: askerSurface)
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

    /// The surface this plate is drawn on (C24b), read from `\.chromeTouchSurface` at the plate and refreshed in
    /// `updateUIView`. `var` for the same reason as `claimLabel`: SwiftUI reuses the view across updates, and a
    /// surface stamp can legitimately change when a subtree is re-hosted.
    var surface: ChromeTouchSurface

    init(label: String, surface: ChromeTouchSurface = .anySurface) {
        claimLabel = label
        self.surface = surface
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
    /// Refuses when: it lives in a different window (see the registry's window scoping); it is DETACHED — its
    /// superview chain does not actually reach that window; it or any ancestor is hidden or fully transparent (a
    /// surface you cannot see must not swallow — the corollary); or it has not laid out yet (a degenerate rect
    /// mid-layout would claim a stray pixel, or worse, the origin).
    ///
    /// It deliberately does NOT try to answer "is this pixel actually on top?". That is occlusion testing —
    /// expensive per tap and fragile enough that its own bugs would leak taps — and it is what the C24b SURFACE
    /// scope replaces. Eligibility here is "drawn and reachable"; whether a drawn thing binds a particular
    /// observer is the surface scope's question, asked in `ChromeTouchClaims.honours`.
    func claim(in window: UIWindow) -> ChromeTouchClaim? {
        guard let ownWindow = self.window, ownWindow === window else { return nil }
        guard isVisible(upTo: window), bounds.width > 0.5, bounds.height > 0.5 else { return nil }
        return ChromeTouchClaim(label: claimLabel, rect: convert(bounds, to: window), surface: surface)
    }

    /// Walks the superview chain UP TO `window`. Any hidden or fully-transparent link makes this claim invisible,
    /// and an invisible surface owns nothing. (SwiftUI unmounts most chrome outright, which `didMoveToWindow`
    /// already handles; this covers the cases it DIMS instead — `.opacity(0)` lands as `alpha = 0` on an
    /// intermediate view, not as an unmount.)
    ///
    /// The walk STOPS AT `window` and refuses if it ever runs off the top without getting there. Given the
    /// caller's `self.window === window` guard that exit is unreachable today — `UIView.window` is itself defined
    /// by walking superviews — so this is a statement of the rule rather than a live branch: eligibility means
    /// "reachable from THIS window", and the walk must never wander past the window into another hierarchy on the
    /// strength of a chain that happens to continue. Detachment is caught one step earlier, by that guard and by
    /// `didMoveToWindow` deregistering the moment an ancestor is removed.
    private func isVisible(upTo window: UIWindow) -> Bool {
        var node: UIView? = self
        while let current = node {
            if current.isHidden || current.alpha <= 0.01 { return false }
            if current === window { return true }
            node = current.superview
        }
        return false
    }
}

// MARK: - The SwiftUI seam

/// The surface stamp (C24b) — see `ChromeTouchSurface` and this file's C24b header.
///
/// Default `.anySurface` so nothing that has not adopted the stamp changes behaviour: an unstamped plate binds
/// every asker, and an unstamped asker respects every plate, which is exactly C24.
private struct ChromeTouchSurfaceKey: EnvironmentKey {
    static let defaultValue: ChromeTouchSurface = .anySurface
}

extension EnvironmentValues {
    /// The surface the surrounding subtree is drawn on. Read by `ChromeTouchClaimPlate` (which stamps every claim
    /// it plants) and by `LoupeTapCatcher` (which asks the registry as the surface it is mounted on).
    var chromeTouchSurface: ChromeTouchSurface {
        get { self[ChromeTouchSurfaceKey.self] }
        set { self[ChromeTouchSurfaceKey.self] = newValue }
    }
}

/// Plants a `ChromeTouchClaimView` behind the surface it is applied to. Sized by SwiftUI to the view it backs,
/// so the claim is the DRAWN PLATE's rect — which is why every call site applies it directly after the
/// `.background(...)` that paints the plate, and never around the padding or the positioning frame that happens
/// to enclose it.
///
/// It reads `\.chromeTouchSurface` rather than taking the surface as an argument, so no call site ever has to
/// name its surface: the stamp is applied ONCE at the root of each surface's own body and every plate inside it
/// inherits. That is the same trick C24 used for registration — the thing you would otherwise have to remember is
/// folded into something you cannot skip.
struct ChromeTouchClaimPlate: UIViewRepresentable {
    let label: String
    @Environment(\.chromeTouchSurface) private var surface

    func makeUIView(context: Context) -> ChromeTouchClaimView {
        ChromeTouchClaimView(label: label, surface: surface)
    }

    func updateUIView(_ uiView: ChromeTouchClaimView, context: Context) {
        uiView.claimLabel = label
        uiView.surface = surface
    }
}

extension View {
    /// STAMP THIS SUBTREE'S SURFACE (C24b). Apply it at the ROOT OF A SURFACE'S OWN BODY — `ViewfinderView`,
    /// `LightTableView`, `StreamView` — never at a shell or a call site, so the stamp travels with the surface
    /// whichever shell mounts it and however many of them are mounted at once. The nearest stamp wins, so a
    /// Light Table mounted INSIDE the viewfinder re-stamps itself correctly.
    ///
    /// Every `claimsChromeTouches` plate below this point claims AS that surface, and every tap observer below it
    /// asks AS that surface.
    func chromeTouchSurface(_ surface: ChromeTouchSurface) -> some View {
        environment(\.chromeTouchSurface, surface)
    }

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
