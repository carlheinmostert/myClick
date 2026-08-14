import SwiftUI

/// The frosted viewfinder backdrop the Light Table plate floats over. It draws the most recent obscured
/// display frame (`ViewfinderModel.livePreview.displayImage`) blurred, with a soft top/bottom edge glow, so the
/// table reads as resting on the camera the photographer just shot from.
///
/// IT IS NOT LIVE BEHIND THE LIGHT TABLE, and that is deliberate on both counts. `LiveFrameStore` caps every
/// card backdrop at ONE frame per second app-wide, because repainting a full-screen blur at camera rate cooked
/// the phone and made scrolling stutter. More decisively, opening the Light Table STOPS the camera outright
/// (`RingNavShell`, `DeferredLightTableCameraStop`), so nothing publishes at all while the table is up and the
/// frost holds the last frame from before it opened.
///
/// Carl looked at this on 2026-08-07, asked what it was meant to show, and chose to LEAVE IT: the frozen frame
/// still grounds the table in where the photographer was, and the blur means nobody mistakes it for a picture.
/// Keeping the camera alive behind the table would cost battery and heat, which is the reason the stop exists.
/// This paragraph is here so the next reader does not "fix" a still backdrop that is doing its job. What was
/// corrected is only this comment, which said "the current live frame" — behind the Light Table it is not. Opaque (`blur(opaque:)` + a black base) so
/// the plate's shadow lands on something solid. When there is NO live frame the two treatments diverge:
/// `.glassCard` paints a flat light frosted grey (`noFrameSurface`, the legibility floor — see below),
/// `.viewfinder` stays plain black.
///
/// TWO TREATMENTS (issue #216):
///   - `.glassCard` (DEFAULT) — the original look tuned to sit BEHIND a glass plate / card: a light
///     blur, a slight BRIGHTEN, a white sheen overlay, and top/bottom white edge glows. Used by the Light
///     Table and the card screens. This is the default so every existing call site stays byte-identical.
///   - `.viewfinder` — the look for the LIVE CAMERA letterbox bars: a HEAVIER blur, NO brighten, NO white
///     sheen, NO edge glow, and a meaningful DARKEN, so the bars clearly recede and the centred sharp
///     picture is the subject (the Apple Camera look). Fed the SAME obscured `displayImage`.
///
/// PRIVACY: the `frame` is always the already-OBSCURED display frame — never a raw camera buffer. A face
/// blurred in the centre stays blurred wherever this backdrop paints it.
///
/// LEGIBILITY: the `.glassCard` backdrop is a light-blurred, slightly BRIGHTENED continuation of the camera
/// frame, so text laid straight onto it (section headers, the footer paragraphs floating between the dark
/// card panels) reads as "white-on-light-blur" — hard to read. Such on-backdrop text uses the shared
/// `View.onFrostedBackdrop(_:)` treatment (Theme.swift): an explicit dark grey (`CardSurfacePalette.panel`,
/// `#292929`) which is legible precisely BECAUSE the frost under it is bright. Text INSIDE the dark
/// `CardPlate` panels stays white as-is — it's already legible on the solid grey.
///
/// That is why the no-frame `.glassCard` case CANNOT be black. `#292929` on black is 1.44:1 — the section
/// headers and footer paragraphs are effectively invisible, worst on the sign-in gate of a fresh install
/// (no frame has ever published while the camera-permission prompt is up: the first screen a new user
/// sees). `noFrameSurface` is the fix: the flat grey the frost would plausibly settle to with nothing
/// behind it, chosen so that same `#292929` copy clears WCAG AA. The `.viewfinder` bars are deliberately
/// EXCLUDED — those bars exist to recede so the sharp centre picture pops, and nothing legibility-critical
/// is ever laid on them.
///
/// The sign-in gate STACKS BOTH, which is why `SignInView.swift`'s `.viewfinder` call site is not a miss:
/// `SignInGateView` grounds itself in `.viewfinder` (its own restoring / timed-out copy is WHITE, and stays
/// legible on that black), and the `.signedOut` branch then mounts `SignInView`'s `translucentCardList()`
/// OVER it — a `.glassCard` backdrop, and the one carrying the dark `#292929` headers and footer copy. So
/// the fresh-install worst case is reached through the inner `.glassCard` layer, not the outer bars.
struct FrostedViewfinderBackdrop: View {
    enum Treatment {
        /// Behind a glass plate / card: light blur, slight brighten, white sheen + edge glow.
        case glassCard
        /// Live-camera letterbox bars: heavier blur, no brighten, no sheen, a meaningful darken.
        case viewfinder
    }

    /// The flat frosted grey the `.glassCard` treatment shows until the first camera frame publishes —
    /// cold launch, the camera-permission prompt, and any rig / preview with no live store injected.
    ///
    /// NOT the plain simulator, despite the obvious assumption: an iOS 26 sim serves a synthetic camera
    /// scene, so the app publishes real frames there and a plain sim run exercises the frame-PRESENT path.
    /// The no-frame path is reproduced on a sim by mounting a rig (rig surfaces mount as `rootView`, below
    /// the app root's `.liveFrameStore(…)` injection, so their card screens genuinely see `frame == nil`).
    ///
    /// CHOSEN BY CONTRAST, NOT BY EYE. On-backdrop copy (`onFrostedBackdrop`) is `CardSurfacePalette.panel`
    /// = `Color(white: 0.16)` = `#292929`; WCAG AA wants 4.5:1 for that body-size text. `Color(white: 0.5609)`
    /// is the exact 4.5:1 break-even, so this sits deliberately lighter for headroom: `#9E9E9E`, **5.43:1**.
    /// It is NOT white — a full-screen white in an otherwise dark app is a launch flash, and the moment it
    /// fires is precisely the moment there is no frame (often at night). A mid grey reads as "the frosted
    /// panel with nothing behind it yet" instead.
    ///
    /// This is the DARKEST the no-frame surface ever gets: the top/bottom edge glows only lift it further
    /// (to `#BBBBBB` at the extreme edge, where the same copy reads 7.58:1), so 5.43:1 is the FLOOR across
    /// the whole screen — including mid-screen, where the glows have faded out and the footer paragraphs sit.
    ///
    /// The dark `CardPlate` panels still read correctly on it. At the shipping card opacity
    /// (`AppSettings.cardOpacityDefault`, pinned at 0.65) the plate composites to `#525252`: its white row
    /// text sits at 7.8:1, and the plate/page step is 2.9:1 — carried by a large filled shape with a 1px lit
    /// rim and a drop shadow, not by a text-sized detail, so the box still reads as a clearly lifted panel.
    /// A fully opaque plate would be a 5.43:1 step. This dark-panel-on-light-page pairing exists nowhere else
    /// in the app (elsewhere the page is near-black `CardSurfacePalette.page`); it is the one place the value
    /// order inverts, and it was checked on a rig-mounted card screen before landing — the rendered backdrop
    /// samples at exactly `#9E9E9E` mid-screen, lifting to `#B7B7B7` under the top and bottom edge glows.
    ///
    /// The `.glassCard` white SHEEN is deliberately not re-applied over this fill: on a flat colour it is a
    /// uniform lighten with no visual information, and folding it in would make the one number above harder
    /// to verify. The top/bottom edge glows DO still draw — they sit outside the `if let frame` branch and
    /// always drew over the old black fallback too — so the surface keeps the same lit-edge frosted material
    /// as the frame-present case.
    static let noFrameSurface = Color(white: 0.62)

    /// How long `noFrameSurface` takes to dissolve once the first frame lands. Brief and unobtrusive —
    /// this happens once per launch, and a hard swap from a light surface to a camera picture is a pop.
    ///
    /// The fade is SYMMETRIC, so it also runs backwards on `publish(nil)` (camera torn down, app
    /// backgrounding): the picture is dropped instantly and the grey fades back up over the black base, which
    /// dips dark for these 0.35s. That is accepted — it is a teardown path with nothing to read, and it still
    /// ends lighter than the black this fallback used to be *permanently*.
    private static let firstFrameCrossFade: Double = 0.35

    let frame: CGImage?
    var treatment: Treatment = .glassCard

    private var blurRadius: CGFloat { treatment == .viewfinder ? 34 : 16 }
    /// Apple-style heavy darken for the viewfinder bars so the centred sharp picture pops; none for cards.
    private var dim: Double { treatment == .viewfinder ? 0.45 : 0 }
    private var brighten: Double { treatment == .viewfinder ? 0 : 0.06 }
    private var showsSheen: Bool { treatment == .glassCard }
    /// Only the card treatment gets the light no-frame surface. The letterbox bars must stay dark — see the
    /// LEGIBILITY note above.
    private var showsNoFrameSurface: Bool { treatment == .glassCard }

    var body: some View {
        // Only `.glassCard` gets the cross-fade scope. `.viewfinder` renders `layers` with NO added modifier
        // of any kind, so the letterbox bars are provably identical to before this change — not merely
        // "inert in practice". `treatment` is fixed per call site, so this branch never flips at runtime.
        if showsNoFrameSurface {
            layers.animation(.easeInOut(duration: Self.firstFrameCrossFade), value: frame == nil)
        } else {
            layers
        }
    }

    /// The stacked layers, shared by both treatments. The cross-fade above is scoped to the HAS-A-FRAME
    /// BOOLEAN, never to `frame` itself: card backdrops re-publish a new image once a second
    /// (`LiveFrameStore.backdropRefreshInterval`) and none of those swaps should animate.
    private var layers: some View {
        ZStack {
            Color.black
            if let frame {
                // CONTAINMENT (A66, Carl 2026-08-13 on build 2412). The fill is hosted inside a `Color.clear` and
                // CLIPPED, so this layer's LAYOUT SIZE is exactly what it was proposed — never the fill's
                // overflow. That is load-bearing, not tidiness.
                //
                // A bare `.resizable().scaledToFill()` with no frame pin reports its OVERFLOWED extent as its
                // size, and a `ZStack` sizes to the union of its children, so the whole backdrop reported the
                // overflow and every parent that measured through it measured a PHANTOM screen. With the 3:4
                // frames this camera publishes, a portrait proposal inflated ~45% on the width: 375x728 was
                // reported as 546 wide (the `-LoupeDiagnostic` dump: screen 546x820 vs resolvedScreen 375x812),
                // 402x778 as 583.5, 402x874 as 655.5. Downstream, the loupe anchored its correct 375-wide
                // true-glass container at the phantom's centre and the whole frame slid 85.5pt right — inset on
                // the left, right edge and the render-progress ring's vertical segments off-glass, backdrop
                // painting out past the frame on the other side.
                //
                // This was convicted ONCE BEFORE and only half-fixed: the viewfinder's back-layer copy was
                // reverted to `Color.black` (`ViewfinderView.swift`, "~45% inflation") while the two copies
                // inside the Light Table overlay survived. Containing it HERE closes all three sites at the
                // source, so no future call site has to remember. It is monotone-safe: layout can only shrink
                // back to what was proposed, never grow.
                //
                // A `Color` fill takes the proposal exactly, and an `.overlay` never resizes its host. That is the
                // house idiom for exactly this: `RingNavShell`'s frozen-frame layer is the same shape
                // (`Color.black.overlay { Image…scaledToFill() }.clipped()`) and its comment records the same
                // number — "~655pt on a 402pt screen … handles flew off-edge, surfaces spilled". The filmstrip's
                // deliberate spill uses it too ("the spill is VISUAL ONLY and does not expand the pinned
                // surface"). This backdrop was simply the copy nobody had come back to. The blur stays INSIDE
                // the host so it is applied to the
                // full overflowing image exactly as before and the clip takes the surplus afterwards; blurring
                // after the clip would sample the cut edges instead. The picture still fills the glass and is
                // still cropped by it — only the reported size changes.
                Color.clear
                    .overlay {
                        Image(decorative: frame, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: blurRadius, opaque: true)
                    }
                    .clipped()
                    .brightness(brighten)
                    .saturation(0.85)
                    .overlay(showsSheen ? Color(white: 0.92).opacity(0.18) : Color.clear)
                    // Apple-style darken: a black scrim over the blurred continuation so the bars recede.
                    // Non-hit-testing so it never blocks anything layered above. Zero for the glass-card case.
                    .overlay(Color.black.opacity(dim).allowsHitTesting(false))
                    // The first frame is revealed by DISSOLVING `noFrameSurface` above it, not by fading the
                    // picture in: two simultaneous opacity fades would dip through a dim half-lit composite
                    // mid-transition. `.identity` mounts the picture instantly, hidden under the still-opaque
                    // surface, and the surface alone carries the cross-fade. `.viewfinder` restates SwiftUI's
                    // DEFAULT `.opacity` transition verbatim, so that treatment keeps its existing behaviour.
                    .transition(showsNoFrameSurface ? .identity : .opacity)
            }
            if showsNoFrameSurface {
                // Sits ABOVE the frame layer so it can dissolve OFF the first frame. Kept mounted (at zero
                // opacity) once a frame exists rather than removed, so the fade is a plain opacity animation
                // on a stable view — no insertion/removal transition to arbitrate.
                Self.noFrameSurface
                    .opacity(frame == nil ? 1 : 0)
                    .allowsHitTesting(false)
            }
            if showsSheen {
                VStack {
                    LinearGradient(colors: [Color.white.opacity(0.30), .clear],
                                   startPoint: .top, endPoint: .bottom).frame(height: 150)
                    Spacer()
                    LinearGradient(colors: [.clear, Color.white.opacity(0.30)],
                                   startPoint: .top, endPoint: .bottom).frame(height: 150)
                }
            }
        }
        .ignoresSafeArea()
    }
}
