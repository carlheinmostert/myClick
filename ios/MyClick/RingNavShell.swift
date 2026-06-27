#if DEBUG
import SwiftUI
import CoreGraphics

// MARK: - RingNavShell — a THREE-surface RING: Stream — Camera — Light Table (prototype, dev-gated)
//
// A throwaway prototype extending the proven two-surface `CameraStreamShell` peer pattern to THREE surfaces
// arranged as a RING that WRAPS at the ends:
//
//        ┌──────────┐      ┌──────────┐      ┌────────────┐
//        │  Stream  │ <--> │  Camera  │ <--> │ Light Table│
//        └──────────┘      └──────────┘      └────────────┘
//             ^                                     ^
//             └──────────────  wrap  ───────────────┘
//
// Camera is the HOME/landing surface (centre).
//
// LAYOUT — OFFSET + CLIP, NOT SUMMED FIXED-WIDTH PANELS (the camera-letterbox fix). The three surfaces are
// FULL-SCREEN layers in a ZStack, each offset by its ring distance from the surface in view:
// `(index - current) * containerW + dragTranslation`. The ACTIVE surface lands at x = 0 and is laid out
// UNCONSTRAINED (`maxWidth/maxHeight: .infinity`, NO `.frame(width:)`), so it expands to the reader's full
// size and full-bleeds EXACTLY like the direct `mainScene` mount of ViewfinderView — same
// `Color.black.ignoresSafeArea()` + preview `.frame(maxWidth:.infinity,maxHeight:.infinity).ignoresSafeArea()`
// contract. The neighbours sit one `containerW` to the left/right (off-screen) and slide in on the cross-drag.
// The shell is `.clipped()` to its own bounds: even if `containerW` slightly UNDER-shoots the true glass, a
// neighbour can never bleed into the active surface — the camera is full-bleed regardless of `containerW`'s
// exactness. `containerW` prefers the TRUE glass measured ABOVE the NavigationStack (injected `glassWidth`,
// reactive to rotation); the active surface NEVER takes its width from it, only the neighbour offsets do, so a
// wrong `containerW` cannot box the camera. This REPLACES the old three-panel HStack with per-panel
// `.frame(width: w)` — the model that letterboxed the camera whenever `w` was off and let neighbours peek.
//
// The two ADJACENT transitions (Stream<->Camera, Camera<->Light Table) use the narrow `crossDragStrip`
// finger-tracking cross-drag (`.highPriorityGesture`). The WRAP (Stream<->Light Table — the two ends of the
// line) is taken via the handle only, as a direct animated jump (a clean cross-fade). The whole shell is
// `.ignoresSafeArea()` so `proxy.size` is the true glass, exactly the orientation fix CameraStreamShell carries.
//
// EACH surface carries a `PeanutHandle` on BOTH its ring-edges, each wearing its DESTINATION's icon + a
// notification count:
//   - Camera:      left -> Stream (unseen inbound count), right -> Light Table (frames awaiting review).
//   - Stream:      right -> Camera (count 0),  left -> Light Table (WRAP).
//   - Light Table: left -> Camera,             right -> Stream (WRAP).
//
// The Light Table room shows the SAME REAL `LightTableSession` the camera's ViewfinderView owns
// (`model.lightTable`) — so the founder's ACTUAL captures appear there (and a clean REAL empty table when there
// are none). No seeded mock content.
//
// GESTURE RULES (critical):
//   - Camera + Stream ring-edges allow BOTH the peanut handle AND the edge cross-drag (`crossDragStrip`).
//   - The LIGHT TABLE allows the handle ONLY — NO edge cross-drag — because the Light Table's own filmstrip
//     pages photos with a horizontal swipe, which a horizontal edge-pan would collide with. On the Light Table
//     the handle tap is the sole way to change surface.
//
// DEV-GATED: mounted ONLY under `-RingNav` (see MyClickApp.rootView) or via Settings > Developer > "Ring nav
// (prototype)". The default/production camera path is byte-unchanged.

struct RingNavShell: View {
    @ObservedObject var model: ViewfinderModel
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings

    /// Dismiss handle for the Settings fullScreenCover entry. nil when mounted as the app root (the `-RingNav`
    /// launch-arg path), where there is nothing to dismiss back to.
    var onClose: (() -> Void)? = nil

    /// THE TRUE GLASS WIDTH, measured at the app ROOT (above the NavigationStack, with `.ignoresSafeArea()`
    /// applied BEFORE the read) and injected in — see the `-RingNav` mount in MyClickApp.swift. This is the
    /// SAME device-true measurement ViewfinderView captures for `deviceScreenSize`. The shell's own interposed
    /// GeometryReader (`proxy.size.width` below) is NOT the true glass on a real device — it is a safe-area /
    /// phantom-inflated value. It drives ONLY the NEIGHBOUR OFFSETS (`(index - current) * containerW`), so the
    /// neighbours park one screen off each edge; the ACTIVE surface is laid out unconstrained and never takes its
    /// width from this value — so even a wrong `glassWidth` cannot box or letterbox the camera (the `.clipped()`
    /// shell hides any neighbour sliver a too-small width leaves on screen). It re-measures on interface-size
    /// change at the root, so it is correct in BOTH portrait and landscape (it is NOT a one-shot
    /// `UIScreen.main.bounds` capture — that is the landscape regression that reverted the original shell). 0
    /// until the first root layout pass, in which case the body falls back to the interposed reader for the
    /// offsets that one frame (the camera is still full-bleed; only the neighbours' resting position is briefly
    /// approximate, and clipped anyway).
    var glassWidth: CGFloat = 0

    /// THE TRUE GLASS HEIGHT, measured at the same app ROOT as `glassWidth` and injected in. The ZStack is framed
    /// to (`glassWidth` x `glassHeight`) — the device-true glass — so the ACTIVE surface (camera) fills the REAL
    /// screen, not the shell's interposed reader's phantom size (the lie that boxed the camera to ~265 wide and
    /// letterboxed it top/bottom). 0 until the first root pass, then falls back to `proxy.size.height`.
    var glassHeight: CGFloat = 0

    /// The three surfaces of the ring, in left -> right order. The `rawValue` is the ring index that drives the
    /// per-surface horizontal offset (`(index - current) * containerW`). The WRAP closes the loop between
    /// `.stream` (the left end) and `.lightTable` (the right end).
    private enum Surface: Int, CaseIterable { case stream = 0, camera = 1, lightTable = 2 }
    @State private var surface: Surface = .camera

    /// The live horizontal drag offset while a cross-drag is in progress (points), added on top of the resting
    /// offset so the panels track the finger. Zeroed (animated) when the drag ends. Same role as CameraStreamShell.
    @State private var dragTranslation: CGFloat = 0

    /// The cross animation — a smooth horizontal move so it reads as "crossing to the next room" (~0.3s). Same
    /// spring CameraStreamShell uses; also drives the WRAP cross-fade.
    private let crossAnimation: Animation = .spring(response: 0.34, dampingFraction: 0.86)

    /// Width of the live edge strip recognising the cross-drag (Camera + Stream only). Matches CameraStreamShell.
    static let edgeStripWidth: CGFloat = 32

    var body: some View {
        GeometryReader { proxy in
            // `containerW` drives ONLY the neighbour OFFSETS — never the active surface's width. Prefer the
            // true glass measured ABOVE the NavigationStack (injected `glassWidth`); fall back to the interposed
            // reader's width before that first root pass lands (and as a belt for any path where it isn't
            // injected). Crucially, even if this number is WRONG, the camera is still full-bleed: the active
            // surface is laid out UNCONSTRAINED (no `.frame(width:)`), it sits at offset 0, and the whole shell
            // is `.clipped()` — so a too-small `containerW` can only fail to push a neighbour fully off-screen,
            // and the clip then hides whatever sliver remains. The camera owns the screen regardless.
            let containerW = glassWidth > 0 ? glassWidth : proxy.size.width
            let containerH = glassHeight > 0 ? glassHeight : proxy.size.height

            // EACH surface is its OWN full-screen layer in a ZStack, offset by its ring distance from the
            // current surface: `(index - current) * containerW`. The ACTIVE surface lands at x = 0 with NO
            // width constraint, so it expands to the reader's full size and full-bleeds EXACTLY like the direct
            // `mainScene` mount of ViewfinderView (same `Color.black.ignoresSafeArea()` + preview
            // `.frame(maxWidth:.infinity,maxHeight:.infinity).ignoresSafeArea()` contract, carried in each
            // panel). Neighbours sit one `containerW` to the left/right, off-screen, and slide in on the
            // cross-drag (`+ dragTranslation`). This replaces the old summed-fixed-width HStack — the model that
            // boxed the camera into a too-narrow column and letterboxed it whenever `containerW` was off.
            ZStack {
                surfaceLayer(.stream,    containerW: containerW) { streamPanel }
                surfaceLayer(.camera,    containerW: containerW) { cameraPanel }
                surfaceLayer(.lightTable, containerW: containerW) { lightTablePanel }
            }
            // FRAME THE ZSTACK TO THE TRUE GLASS (injected glass W x H), NOT the interposed reader's phantom
            // proxy.size. That lie is exactly what sized the camera to ~265pt and letterboxed it: the surfaces
            // fill the ZStack, so the ZStack MUST be the real screen. The active surface then full-bleeds the
            // real glass identically to the direct mount. Falls back to proxy.size only before the first root pass.
            .frame(width: containerW, height: containerH)
            .animation(crossAnimation, value: surface)
            // SAFETY BELT: clip the shell to its own bounds so a neighbour can NEVER bleed into the active
            // surface even if `containerW` slightly UNDER-shoots the true glass. The active (camera) surface is
            // full-bleed; the clip guarantees nothing overlaps it, making the camera robust to ANY measurement
            // error in `containerW`.
            .clipped()
            // DEV-ONLY READOUT: the numbers behind the layout, so the founder can read them on glass if anything
            // still looks off. Top-leading, faint, clearly marked, trivially removable later. Only under the
            // prototype gate (the whole shell is `#if DEBUG`, mounted only via `-RingNav` / Settings > Developer).
            .overlay(alignment: .topLeading) {
                Text("DEV glass \(Int(containerW))x\(Int(containerH)) · proxy \(Int(proxy.size.width)) · scr \(Int(UIScreen.main.bounds.width))")
                    .font(.system(size: 9, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.4), in: Capsule())
                    .padding(.leading, 10).padding(.top, 8)
                    .allowsHitTesting(false)
            }
        }
        // The reader MUST span the full glass (CameraStreamShell's orientation fix, carried over VERBATIM): a
        // safe-area-inset reader re-bases ViewfinderView's full-bleed preview into a wrongly-shaped box and reads
        // as rotated in portrait. Ignoring the safe area makes proxy.size the true glass and lets descendants'
        // own `.ignoresSafeArea()` reach the device edges. The active surface takes its full-bleed size from THIS
        // reader (unconstrained); `containerW` is used ONLY for the neighbour offsets.
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
    }

    /// One full-screen surface layer in the ring's ZStack. The surface is laid out UNCONSTRAINED to the full
    /// reader size (`maxWidth/maxHeight: .infinity`) — so the active one (offset 0) full-bleeds identically to
    /// the direct ViewfinderView mount — and pushed `(index - current) * containerW` horizontally so neighbours
    /// wait one screen off each edge and slide in with the finger (`dragTranslation`). The off-screen neighbours
    /// keep mounting (their gestures gate on `surface ==` inside each panel), but the `.clipped()` shell hides
    /// them; the active surface is never given a measured width it can get wrong.
    @ViewBuilder
    private func surfaceLayer<Content: View>(_ s: Surface,
                                             containerW: CGFloat,
                                             @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(x: ringOffset(for: s, containerW: containerW))
    }

    /// The horizontal offset for a surface relative to the one in view: its ring index minus the current index,
    /// times one container width, plus the live drag. The active surface resolves to `0 + dragTranslation`, so
    /// it sits dead-centre / full-bleed at rest. `containerW` is the body's per-pass width (true glass when
    /// injected, else the interposed-reader fallback) — passed in, never stored, so it stays purely a function
    /// of the current layout and re-resolves correctly on rotation.
    private func ringOffset(for s: Surface, containerW: CGFloat) -> CGFloat {
        CGFloat(s.rawValue - surface.rawValue) * containerW + dragTranslation
    }

    // MARK: - Stream room (ring index 0, left end)

    @ViewBuilder
    private var streamPanel: some View {
        ZStack {
            // The SAME live Stream composition the dev Settings entry builds, landing on Inbound, with its
            // back handle wired to slide the shell home to the camera.
            StreamingUIRig.liveStreamEntry(onBack: { cross(to: .camera) })
        }
        // RIGHT ring-edge -> Camera (the linear neighbour). Handle + edge cross-drag both live here (Stream feed
        // scrolls vertically, so a horizontal edge-pan is safe). Camera glyph, count 0.
        .overlay(alignment: .trailing) {
            edgeWithDrag(
                edge: .trailing,
                handle: PeanutHandle(edge: .trailing, destination: .camera, count: 0,
                                     label: "Back to the camera",
                                     identifier: "ring-handle-stream-to-camera") { cross(to: .camera) },
                visible: surface == .stream,
                commit: { shouldCross in shouldCross ? cross(to: .camera) : settleBack() }
            )
        }
        // LEFT ring-edge -> Light Table (the WRAP — the two ends of the line meet). HANDLE ONLY (no cross-drag):
        // the wrap is not in the linear HStack, so it is a direct animated jump.
        .overlay(alignment: .leading) {
            handleOnly(
                PeanutHandle(edge: .leading, destination: .lightTable,
                             count: lightTableReviewCount,
                             label: "Wrap to the Light Table",
                             identifier: "ring-handle-stream-to-lighttable") { wrap(to: .lightTable) },
                visible: surface == .stream
            )
        }
    }

    // MARK: - Camera room (ring index 1, centre / home)

    @ViewBuilder
    private var cameraPanel: some View {
        ZStack {
            // The REAL camera, completely unchanged — same model/queue/settings. The shell only wraps it, and
            // the `.ignoresSafeArea()` above keeps its full-bleed preview orientation-correct.
            ViewfinderView(model: model, queue: queue, settings: settings)
        }
        // LEFT ring-edge -> Stream (the linear neighbour). Handle + edge cross-drag both live here.
        .overlay(alignment: .leading) {
            edgeWithDrag(
                edge: .leading,
                handle: PeanutHandle(edge: .leading, destination: .stream,
                                     count: inboundUnseenCount,
                                     label: "Open the Stream",
                                     identifier: "ring-handle-camera-to-stream") { cross(to: .stream) },
                visible: surface == .camera,
                commit: { shouldCross in shouldCross ? cross(to: .stream) : settleBack() }
            )
        }
        // RIGHT ring-edge -> Light Table (the linear neighbour). Handle + edge cross-drag both live here.
        .overlay(alignment: .trailing) {
            edgeWithDrag(
                edge: .trailing,
                handle: PeanutHandle(edge: .trailing, destination: .lightTable,
                                     count: lightTableReviewCount,
                                     label: "Open the Light Table",
                                     identifier: "ring-handle-camera-to-lighttable") { cross(to: .lightTable) },
                visible: surface == .camera,
                commit: { shouldCross in shouldCross ? cross(to: .lightTable) : settleBack() }
            )
        }
    }

    // MARK: - Light Table room (ring index 2, right end)

    @ViewBuilder
    private var lightTablePanel: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let session = model.lightTable {
                // The SAME REAL Light Table session the camera's ViewfinderView owns (`model.lightTable`) — so the
                // founder's ACTUAL captures appear here, and a clean REAL empty table when there are none. The
                // seeded RingLightTableSeed placeholder (the red/green publish-band test bars + "1/3" mock frames)
                // is gone. Wired with the SAME minimal init the panel used before (session + the live frame for
                // the frosted backdrop + the photo saver), plus `processingCount` so its `index / total` matches
                // the camera badge. Publish context / device-size threading stay on their defaults here (the
                // prototype's Light Table is feel-able without them); the camera's own mount remains the fully
                // wired one and is unchanged.
                LightTableView(session: session,
                               liveFrame: model.displayImage,
                               saver: PhotoLibrarySaver(),
                               processingCount: model.processingCount,
                               onPowerOff: {
                                   // The Light Table's power switch returns to the camera (the ring's home).
                                   cross(to: .camera)
                               })
            } else {
                // The session is nil ONLY if the encrypted pocket couldn't open (no Keychain key, etc.) — the
                // same fail-soft state the camera shows. Calm placeholder, never a crash.
                Color.black.ignoresSafeArea()
                    .overlay(Text("Light Table unavailable").foregroundStyle(.white.opacity(0.6)))
            }
        }
        // LEFT ring-edge -> Camera (the linear neighbour). HANDLE ONLY — the Light Table's filmstrip pages photos
        // with a horizontal swipe, so an edge cross-drag would collide (the critical gesture rule).
        .overlay(alignment: .leading) {
            handleOnly(
                PeanutHandle(edge: .leading, destination: .camera, count: 0,
                             label: "Back to the camera",
                             identifier: "ring-handle-lighttable-to-camera") { cross(to: .camera) },
                visible: surface == .lightTable
            )
        }
        // RIGHT ring-edge -> Stream (the WRAP — the two ends of the line meet). HANDLE ONLY, same reason.
        .overlay(alignment: .trailing) {
            handleOnly(
                PeanutHandle(edge: .trailing, destination: .stream,
                             count: inboundUnseenCount,
                             label: "Wrap to the Stream",
                             identifier: "ring-handle-lighttable-to-stream") { wrap(to: .stream) },
                visible: surface == .lightTable
            )
        }
    }

    // MARK: - Edge composition helpers

    /// A live edge STRIP carrying both the cross-drag AND the peanut handle (Camera + Stream edges). A full-height
    /// clear strip owns the horizontal cross-drag; the handle rides its centre as the affordance + tap target.
    /// Mounted/hit-testable only when its surface is in view.
    @ViewBuilder
    private func edgeWithDrag(edge: PeanutHandle.Edge,
                              handle: PeanutHandle,
                              visible: Bool,
                              commit: @escaping (_ shouldCross: Bool) -> Void) -> some View {
        Color.clear
            .frame(width: Self.edgeStripWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .crossDragStrip(edge: edge.crossEdge, translation: $dragTranslation, commit: commit)
            .overlay(handle)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
    }

    /// A handle-ONLY edge (Light Table edges + the two wrap edges): the peanut handle alone, NO cross-drag strip.
    /// Anchored against the safe area like the existing EdgeHandle. Mounted/hit-testable only when its surface is
    /// in view.
    @ViewBuilder
    private func handleOnly(_ handle: PeanutHandle, visible: Bool) -> some View {
        handle
            .frame(maxHeight: .infinity)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
    }

    // MARK: - Crossing + wrapping

    /// LINEAR cross to an adjacent surface: animate the surface change and clear any residual drag in the same
    /// transaction, so a tap or a committed drag both resolve through the one smooth slide (the per-surface
    /// offsets recompute against the new `surface` and the spring interpolates them).
    private func cross(to target: Surface) {
        withAnimation(crossAnimation) {
            surface = target
            dragTranslation = 0
        }
    }

    /// WRAP to a NON-adjacent surface (the two ends of the line): the same `surface` state drives the per-surface
    /// offsets, so changing it animates the destination in from its off-screen rest position; the quick spring
    /// keeps it smooth (a cross-fade-feeling jump rather than a slow multi-screen sweep).
    private func wrap(to target: Surface) {
        withAnimation(crossAnimation) {
            surface = target
            dragTranslation = 0
        }
    }

    /// A drag that did not pass the commit threshold — settle the panels back to the resting position.
    private func settleBack() {
        withAnimation(crossAnimation) { dragTranslation = 0 }
    }

    // MARK: - Counts

    /// Unseen inbound Stream items. The live Stream's read-state isn't cheaply readable from the shell, so the
    /// prototype stubs a small non-zero value to exercise the RED-numeral state on the Stream-bound handles.
    private var inboundUnseenCount: Int { 3 }

    /// Frames awaiting review on the REAL Light Table — the SAME `onTableCount` the camera badge shows (pocket
    /// count + in-flight captures). Drives the count on the Light-Table-bound handles, so a real capture bumps
    /// the handle's numeral the instant the shutter fires, exactly like the viewfinder pill. `@MainActor`-safe:
    /// the body reads it on the main actor.
    private var lightTableReviewCount: Int { model.onTableCount }
}

// MARK: - PeanutHandle — the new edge handle (replaces EdgeHandle for this prototype)
//
// Two equal circles of radius R stacked VERTICALLY (centres 1.2·R apart) joined into a "peanut" whose left/right
// waist is SMOOTHED with concave fillet arcs (radius ≈0.5·R) — a soft pinch ~0.85 of the lobe width, NOT a sharp
// cusp. One continuous outline: a thin hairline stroke, filled with translucent neutral chrome that reads over
// the live camera (monochrome, matching CameraStreamShell's EdgeHandle: ~black 0.34 fill + white 0.28 hairline,
// white glyph).
//
// CONTENTS:
//   - TOP lobe: an SF Symbol for the DESTINATION surface (camera = "camera", stream = "square.stack",
//     light table = "rectangle.stack"). The icon says WHERE the handle takes you.
//   - BOTTOM lobe: a notification COUNT, ALWAYS shown (default "0"), muted white when 0, RED NUMERAL when >= 1
//     (a red numeral only — NOT a red background fill).
//
// REVEAL: the handle sits 45% OFF the screen edge — so 55% of its width is visible at rest (the founder's
// tuned reveal). The icon + number are OPTICALLY positioned within that VISIBLE slice: each is placed
// 0.275·W IN FROM THE VISIBLE (inner) edge, with NO further horizontal nudge (contentNudgeX = 0) — so the
// content sits 2pt CLOSER to the screen edge than the previous +2-toward-visible tuning (founder nudge). The
// glyph still rides −2pt up / the count +2pt down. No dynamic glide/recentre — static at 45% off. Both
// orientations: anchored via `.overlay(alignment:)` against the safe area; the icon/number do NOT
// counter-rotate.
//
// LEFT/RIGHT SYMMETRY (founder-reported fix): a leading (left) handle and a trailing (right) handle are exact
// MIRROR IMAGES — identical 45%-off reveal magnitude, identical 0.275·W content inset measured from the
// VISIBLE edge, identical sizes. Every left/right-dependent value is expressed as a single magnitude times a
// mirrored sign (`visibleEdgeX` / `inwardSign` below), so there is no path by which one edge can stick out
// further than the other.

struct PeanutHandle: View {
    enum Edge {
        case leading, trailing
        /// Map to the reused `crossDragStrip`'s edge type (CameraStreamShell's `EdgeHandle.Edge`), so the ring's
        /// cross-drag direction-clamp matches the shipped two-surface shell exactly.
        var crossEdge: EdgeHandle.Edge { self == .leading ? .leading : .trailing }
    }

    /// The ring destinations a handle can point to (drives the TOP-lobe glyph).
    enum Destination {
        case camera, stream, lightTable
        var symbol: String {
            switch self {
            case .camera:     return "camera"
            case .stream:     return "square.stack"
            case .lightTable: return "rectangle.stack"
            }
        }
    }

    let edge: Edge
    let destination: Destination
    /// The BOTTOM-lobe notification count. Always rendered (0 shows a muted "0"); >= 1 shows a RED numeral.
    let count: Int
    let label: String
    let identifier: String
    let onTap: () -> Void

    // MARK: Tunable geometry (Carl tunes on glass)
    //
    // The mockup basis the founder tuned against: W = 2·R (peanut width), H = 3.2·R (height), the TOP lobe
    // centre at 0.3125·H from the top and the BOTTOM lobe centre at 0.6875·H. The existing PeanutShape already
    // realises exactly this — with `lobeGapFactor = 1.2`, shapeHeight = 2R + 1.2R = 3.2R, the top lobe centre
    // sits at R = 0.3125·H and the bottom at 2.2R = 0.6875·H — so the smoothed Shape geometry is UNCHANGED and
    // the tuned values below map straight onto it.

    /// Lobe radius. Everything else scales off this. R = 20 gives the handle W = 2R ≈ 40pt (size 100%).
    static let R: CGFloat = 20
    /// Vertical centre-to-centre distance between the two lobes, as a multiple of R (gives H = 3.2·R and the
    /// 0.3125·H / 0.6875·H lobe centres).
    static let lobeGapFactor: CGFloat = 1.2
    /// Waist fillet (concave smoothing) radius, as a multiple of R. ~0.5·R is a soft pinch, not a cusp.
    static let waistFilletFactor: CGFloat = 0.5
    /// Fill + hairline chrome (monochrome, matched to EdgeHandle).
    static let fillOpacity: Double = 0.34
    static let hairlineOpacity: Double = 0.28
    static let hairlineWidth: CGFloat = 1

    /// REVEAL: the fraction of the handle width that is pushed OFF the screen edge at rest. 0.45 off => 55%
    /// visible (the founder's tuned reveal). The SAME magnitude is used on both edges (mirrored sign), so the
    /// left and right handles reveal identically.
    static let offEdgeFraction: CGFloat = 0.45
    /// Content inset from the VISIBLE (inner) edge, as a fraction of W: the optical centre of the visible slice.
    static let contentInsetFraction: CGFloat = 0.275
    /// Per-axis nudge after the base placement (founder's tuning): X toward the SCREEN EDGE; the glyph up, the
    /// count down. Mirrored in sign on the opposite edge so both handles stay mirror images. Set to 0 (was +2
    /// toward the VISIBLE/inner side) so the founder's tuned content now sits 2pt CLOSER to the screen edge —
    /// applied symmetrically to both mirrored edges via `inwardSign` in `contentX`.
    static let contentNudgeX: CGFloat = 0
    static let glyphNudgeY: CGFloat = -2
    static let countNudgeY: CGFloat = 2
    /// Glyph + count point sizes (founder's tuning), fixed in points (not R-scaled) so 13pt stays 13pt.
    static let glyphPointSize: CGFloat = 13
    static let countPointSize: CGFloat = 13

    private var R: CGFloat { Self.R }
    /// Full peanut width (W = one lobe diameter = 2R) and height (H = two lobes + the gap = 3.2R).
    private var shapeWidth: CGFloat { R * 2 }
    private var shapeHeight: CGFloat { R * 2 + R * Self.lobeGapFactor }

    // MARK: Mirror helpers — every left/right value is a magnitude × a mirrored sign, so the two edges match.

    /// The local x of the VISIBLE (inner) edge of the shape frame: leading handle pushes off the LEFT, so its
    /// visible edge is the RIGHT (x = W); trailing pushes off the RIGHT, so its visible edge is the LEFT (x = 0).
    private var visibleEdgeX: CGFloat { edge == .leading ? shapeWidth : 0 }
    /// The sign that points from the visible edge INWARD (toward the shape centre): leading visible edge is the
    /// right, so inward is −x; trailing visible edge is the left, so inward is +x.
    private var inwardSign: CGFloat { edge == .leading ? -1 : 1 }

    /// Horizontal offset that pushes 45% of the peanut off the screen edge. Leading pushes LEFT (negative);
    /// trailing pushes RIGHT (positive) — the same magnitude, mirrored.
    private var offEdgeShift: CGFloat {
        let off = shapeWidth * Self.offEdgeFraction
        return edge == .leading ? -off : off
    }

    /// Shared content X (glyph + count): 0.275·W in from the visible edge, then +2pt nudge TOWARD the visible
    /// side. Expressed in the shape's local frame so `.position(x:)` lands it identically (mirrored) on both edges.
    private var contentX: CGFloat {
        let base = visibleEdgeX + inwardSign * (shapeWidth * Self.contentInsetFraction)
        // Toward the visible side = opposite of inward.
        return base - inwardSign * Self.contentNudgeX
    }
    /// Glyph Y = 0.3125·H (top lobe centre) − 2pt up.
    private var glyphY: CGFloat { shapeHeight * 0.3125 + Self.glyphNudgeY }
    /// Count Y = 0.6875·H (bottom lobe centre) + 2pt down.
    private var countY: CGFloat { shapeHeight * 0.6875 + Self.countNudgeY }

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topLeading) {
                PeanutShape(lobeRadius: R,
                            lobeGap: R * Self.lobeGapFactor,
                            waistFillet: R * Self.waistFilletFactor)
                    .fill(Color.black.opacity(Self.fillOpacity))
                    .overlay(
                        PeanutShape(lobeRadius: R,
                                    lobeGap: R * Self.lobeGapFactor,
                                    waistFillet: R * Self.waistFilletFactor)
                            .stroke(Color.white.opacity(Self.hairlineOpacity), lineWidth: Self.hairlineWidth)
                    )
                    .frame(width: shapeWidth, height: shapeHeight)

                // Glyph + count placed ABSOLUTELY in the shape's local frame, each `contentX` in from the
                // visible edge — so a left handle and a right handle are exact mirror images.
                Image(systemName: destination.symbol)
                    .font(.system(size: Self.glyphPointSize, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .position(x: contentX, y: glyphY)
                Text("\(count)")
                    .font(.system(size: Self.countPointSize, weight: .bold))
                    .monospacedDigit()
                    // RED numeral only when there's something to see; muted white at zero. No red background.
                    .foregroundStyle(count >= 1 ? Color.red : Color.white.opacity(0.55))
                    .position(x: contentX, y: countY)
            }
            .frame(width: shapeWidth, height: shapeHeight)
            // Push 45% of the handle off the screen edge — static, no dynamic glide.
            .offset(x: offEdgeShift)
            // Clip the off-screen part so it doesn't overdraw the neighbouring panel during a slide.
            .contentShape(PeanutShape(lobeRadius: R,
                                      lobeGap: R * Self.lobeGapFactor,
                                      waistFillet: R * Self.waistFilletFactor)
                .offset(x: offEdgeShift))
        }
        .buttonStyle(.plain)
        // Anchor against the safe area so it re-resolves in both orientations, like the existing EdgeHandle. The
        // root frame is exactly the shape width and pinned hard to the matching screen edge, so the off-edge
        // reveal is the SOLE source of how far the peanut tucks — identical on both sides.
        .frame(maxHeight: .infinity, alignment: .center)
        .frame(maxWidth: shapeWidth, alignment: edge == .leading ? .leading : .trailing)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - PeanutShape — the continuous two-lobe outline with a smoothed concave waist
//
// Built in the rect (width = 2R, height = 2R + gap), origin top-left, lobes centred horizontally. The outline is
// one continuous path: top lobe arc (open at the bottom) -> right concave fillet arc into the waist -> bottom
// lobe arc -> left concave fillet arc back up. The concave fillets (radius `waistFillet`) replace the sharp cusp
// where two tangent circles would meet, pinching the waist to ~0.85 of the lobe width with a soft fillet.
private struct PeanutShape: Shape {
    let lobeRadius: CGFloat   // R
    let lobeGap: CGFloat      // centre-to-centre vertical distance
    let waistFillet: CGFloat  // concave smoothing radius at the waist

    func path(in rect: CGRect) -> Path {
        let r = lobeRadius
        let cx = rect.midX
        let topC = CGPoint(x: cx, y: rect.minY + r)            // top lobe centre
        let botC = CGPoint(x: cx, y: rect.minY + r + lobeGap)  // bottom lobe centre
        let halfGap = lobeGap / 2                              // each lobe centre is halfGap from the waist line
        let waistY = (topC.y + botC.y) / 2

        // The concave waist fillet, computed by EXTERNAL TANGENCY so the outline is one smooth curve — no cusp,
        // no crossing. Each side has a fillet circle of radius `f` whose centre sits OUT to the side at the waist
        // line; the fillet bulges INWARD (concave), externally tangent to both lobes. External tangency means the
        // fillet centre is `r + f` from each lobe centre. By symmetry the fillet centre is on the waist line, so
        // its horizontal distance from the axis is dx = sqrt((r+f)² - halfGap²). `f` is clamped so a real
        // (non-NaN) dx exists and the pinch stays inside the lobe width.
        let f = max(0, min(waistFillet, r - 0.5))
        let need = (r + f) * (r + f) - halfGap * halfGap
        // If the gap is too wide for the chosen fillet to reach (or f≈0), fall back to two plain tangent circles
        // (a soft cusp) rather than draw a broken curve — fail to the simplest correct shape, never a glitch.
        guard need > 0 else { return twoLobeFallback(topC: topC, botC: botC, r: r) }
        let dx = need.squareRoot()
        let rightFilletC = CGPoint(x: cx + dx, y: waistY)
        let leftFilletC  = CGPoint(x: cx - dx, y: waistY)

        // The tangent point between a lobe and a fillet lies ON the line joining their centres, `r` out from the
        // lobe centre. The angle (measured at the lobe centre, screen coords with +y DOWN) toward the right
        // fillet from the TOP lobe:
        let aTopRight = atan2(rightFilletC.y - topC.y, rightFilletC.x - topC.x)   // points down-right
        let aBotRight = atan2(rightFilletC.y - botC.y, rightFilletC.x - botC.x)   // points up-right
        // The angle at the fillet centre toward each lobe's tangent point (the fillet arc sweeps BETWEEN these).
        let fTopRight = atan2(topC.y - rightFilletC.y, topC.x - rightFilletC.x)   // up-left
        let fBotRight = atan2(botC.y - rightFilletC.y, botC.x - rightFilletC.x)   // down-left
        let aTopLeft = atan2(leftFilletC.y - topC.y, leftFilletC.x - topC.x)      // down-left
        let aBotLeft = atan2(leftFilletC.y - botC.y, leftFilletC.x - botC.x)      // up-left
        let fTopLeft = atan2(topC.y - leftFilletC.y, topC.x - leftFilletC.x)      // up-right
        let fBotLeft = atan2(botC.y - leftFilletC.y, botC.x - leftFilletC.x)      // down-right

        var p = Path()
        // Top lobe: sweep clockwise from the TOP (-90°) around the RIGHT down to the right-waist tangent.
        p.addArc(center: topC, radius: r,
                 startAngle: .radians(-Double.pi / 2), endAngle: .radians(aTopRight), clockwise: false)
        // Right fillet: concave arc from the top-lobe tangent down to the bottom-lobe tangent (sweep the SHORT
        // way, which is clockwise:true here — the fillet bulges inward toward the axis).
        p.addArc(center: rightFilletC, radius: f,
                 startAngle: .radians(fTopRight), endAngle: .radians(fBotRight), clockwise: true)
        // Bottom lobe: clockwise from the right-waist tangent around the BOTTOM to the left-waist tangent.
        p.addArc(center: botC, radius: r,
                 startAngle: .radians(aBotRight), endAngle: .radians(aBotLeft), clockwise: false)
        // Left fillet: concave arc from the bottom-lobe tangent up to the top-lobe tangent.
        p.addArc(center: leftFilletC, radius: f,
                 startAngle: .radians(fBotLeft), endAngle: .radians(fTopLeft), clockwise: true)
        // Top lobe: from the left-waist tangent back up to the top, closing the outline.
        p.addArc(center: topC, radius: r,
                 startAngle: .radians(aTopLeft), endAngle: .radians(Double.pi * 1.5), clockwise: false)
        p.closeSubpath()
        return p
    }

    /// Degenerate fallback: two plain tangent lobe circles (a soft cusp at the waist) when the chosen fillet
    /// can't span the gap. Correct and continuous, just without the smoothed pinch — never a broken curve.
    private func twoLobeFallback(topC: CGPoint, botC: CGPoint, r: CGFloat) -> Path {
        var p = Path()
        p.addArc(center: topC, radius: r, startAngle: .radians(-Double.pi / 2),
                 endAngle: .radians(Double.pi / 2), clockwise: false)
        p.addArc(center: botC, radius: r, startAngle: .radians(Double.pi / 2),
                 endAngle: .radians(Double.pi * 1.5), clockwise: false)
        p.closeSubpath()
        return p
    }
}

#endif
