import SwiftUI

// MARK: - CameraStreamShell — the camera and the Stream as top-level PEERS (docs/myclick-streaming.md §15)
//
// The Stream is not a screen buried inside the camera; it is a top-level surface, a PEER to the camera. The
// two surfaces are fixed neighbours — the Stream on the LEFT, the camera on the RIGHT — laid side by side in
// one horizontal space. You cross between them with an EDGE HANDLE: a small handle at the screen edge nearest
// the other room, dragged (or tapped) across with a horizontal SLIDE animation. A left-edge handle in the
// camera opens the Stream; a right-edge handle in the Stream returns to the camera. Opening the Stream cold or
// from the camera's edge handle lands on INBOUND (StreamView -> StreamViewModel.side defaults to .inbound).
//
// WHY AN EDGE HANDLE, NOT A GLOBAL SWIPE: the camera owns its own gestures (shutter, the floating tool pill's
// drag, pinch-to-zoom) and the Stream's feed scrolls VERTICALLY. The vertical feed is what makes a HORIZONTAL
// cross safe — but only a NARROW leading/trailing strip listens for the cross-drag, so the gesture never
// collides with the camera's gestures or the feed's vertical scroll. The strip is a dedicated zone, not the
// whole screen.
//
// WHAT THIS WRAPS: the EXISTING `ViewfinderView` UNCHANGED on the camera side (same model/queue/settings; the
// root `.liveFrameStore` etc. still flow down because the shell is mounted INSIDE the app root's
// NavigationStack). The Stream side is the SAME live composition the dev Settings entry builds, via
// `StreamingUIRig.liveStreamEntry(onBack:)` (real Supabase relay + real encrypted-pocket byte path + sign-in
// gating), landing on Inbound and wiring its back handle to slide home. Streaming is post-v1.0 and DEBUG-gated
// today (StreamingUIRig is `#if DEBUG`), so in a Release build the shell degrades to the camera alone with no
// handle — the camera path is byte-identical to mounting `ViewfinderView` directly.
//
// BOTH ORIENTATIONS: the handle is anchored with `.overlay(alignment:)` against the safe area, so it re-resolves
// against the current safe frame in portrait and landscape alike. Its chevron points horizontally toward the
// other room (left = to the Stream, right = back to the camera), which reads correctly regardless of device
// rotation, so no glyph counter-rotation is needed. Monochrome white chrome — no colour-coding.

struct CameraStreamShell: View {
    @ObservedObject var model: ViewfinderModel
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings

    /// Which room is in view. Default `.camera` — the shell always opens on the camera; the Stream is a
    /// cross away. The slide animation is driven off changes to this.
    private enum Surface { case camera, stream }
    @State private var surface: Surface = .camera

    /// The live horizontal drag offset while a cross-drag is in progress, in points, added on top of the
    /// resting offset so the two rooms track the finger. Zeroed (animated) when the drag ends.
    @State private var dragTranslation: CGFloat = 0

    /// The cross animation — a smooth horizontal move so it reads as "crossing to the other room" (~0.3s).
    private let crossAnimation: Animation = .spring(response: 0.34, dampingFraction: 0.86)

    /// Width of the LIVE edge strip — the full-height zone along the screen edge that recognises the cross
    /// swipe (Carl: the edge should be live from anywhere, not just on the handle). Generous enough to be an
    /// easy edge-pan target, narrow enough not to swallow the camera's own gestures; tunable.
    static let edgeStripWidth: CGFloat = 32

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width

            // Stream on the LEFT (index 0), camera on the RIGHT (index 1); each panel is one screen wide.
            // The pair is shifted LEFT by one screen width when the camera is showing, so the camera (the
            // right panel) fills the viewport and the Stream waits just off the left edge.
            HStack(spacing: 0) {
                streamPanel
                    .frame(width: w)
                cameraPanel
                    .frame(width: w)
            }
            .frame(width: w * 2, alignment: .leading)
            .offset(x: restingOffset(forWidth: w) + dragTranslation)
            .animation(crossAnimation, value: surface)
        }
        // The GeometryReader MUST span the full glass. ViewfinderView's live preview full-bleeds the
        // screen (Color.black.ignoresSafeArea + the preview's own .ignoresSafeArea + scaledToFit). A
        // safe-area-INSET GeometryReader re-bases that contract and pins the camera to an inset-width
        // column, so the upright (.right) preview gets fitted into a wrongly-shaped box and reads as
        // ROTATED in portrait — the regression vs mounting ViewfinderView directly as the root. Ignoring
        // the safe area here makes proxy.size the true glass again and lets the descendants' .ignoresSafeArea
        // reach the device edges, exactly as on staging. Panels stay one screen wide; the offset/peer-nav
        // math is unchanged.
        .ignoresSafeArea()
        // Edge swallows nothing the camera or feed needs: only the narrow leading/trailing strips below
        // listen for the cross-drag; the rest of each panel keeps its own gestures untouched.
        .ignoresSafeArea(.keyboard)   // never let a keyboard reflow the two-room canvas
    }

    /// The resting horizontal offset of the two-panel HStack for the current surface. Camera showing =
    /// shifted left by one width (the right panel fills the screen); Stream showing = no shift (the left
    /// panel fills the screen).
    private func restingOffset(forWidth w: CGFloat) -> CGFloat {
        switch surface {
        case .camera: return -w
        case .stream: return 0
        }
    }

    // MARK: - Camera room (right)

    @ViewBuilder
    private var cameraPanel: some View {
        ZStack {
            // The EXISTING camera, completely unchanged — same model/queue/settings. The shell only wraps it.
            ViewfinderView(model: model, queue: queue, settings: settings)
        }
        // The left-edge handle opens the Stream. A dedicated narrow leading strip, anchored against the safe
        // area so it re-resolves in both orientations. Only mounted where the Stream exists (DEBUG today).
        .overlay(alignment: .leading) {
            #if DEBUG
            // The WHOLE leading edge is live (Carl: a normal screen-edge swipe from ANYWHERE along the edge
            // crosses — you shouldn't have to hit the small handle). A full-height clear strip carries the
            // horizontal cross-drag; the visible EdgeHandle rides its centre purely as the "what to do" hint
            // and the tap target. The drag is horizontal-biased, so it never fights the camera's own gestures;
            // only live while the camera room is in view.
            Color.clear
                .frame(width: Self.edgeStripWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .crossDragStrip(edge: .leading,
                                translation: $dragTranslation,
                                commit: { shouldCross in
                                    if shouldCross { cross(to: .stream) } else { settleBack() }
                                })
                .overlay(EdgeHandle(edge: .leading, label: "Open the Stream") { cross(to: .stream) })
                .opacity(surface == .camera ? 1 : 0)
                .allowsHitTesting(surface == .camera)
            #endif
        }
    }

    // MARK: - Stream room (left)

    @ViewBuilder
    private var streamPanel: some View {
        #if DEBUG
        ZStack {
            // The SAME live Stream composition the dev Settings entry builds, landing on Inbound, with its
            // back handle wired to slide the shell home to the camera.
            StreamingUIRig.liveStreamEntry(onBack: { cross(to: .camera) })
        }
        // The right-edge handle returns to the camera (in addition to the Stream's own header back chevron,
        // which is also wired to `cross(to: .camera)` via `liveStreamEntry`). A narrow trailing strip,
        // anchored against the safe area so it re-resolves in both orientations.
        .overlay(alignment: .trailing) {
            // The WHOLE trailing edge is live, same as the camera's leading edge. Safe here because the Stream
            // feed scrolls VERTICALLY (§15.1) — a horizontal edge-pan never competes with the scroll. The
            // EdgeHandle rides the strip's centre as the affordance + tap target.
            Color.clear
                .frame(width: Self.edgeStripWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .crossDragStrip(edge: .trailing,
                                translation: $dragTranslation,
                                commit: { shouldCross in
                                    if shouldCross { cross(to: .camera) } else { settleBack() }
                                })
                .overlay(EdgeHandle(edge: .trailing, label: "Back to the camera") { cross(to: .camera) })
                .opacity(surface == .stream ? 1 : 0)
                .allowsHitTesting(surface == .stream)
        }
        #else
        // Streaming is post-v1.0 and DEBUG-gated; in Release there is no Stream room (the camera fills the
        // shell and no handle is shown). Kept as an empty panel so the HStack geometry is unchanged.
        Color.clear
        #endif
    }

    // MARK: - Crossing

    /// Cross to a room: animate the surface change and clear any residual drag translation in the same
    /// transaction, so a tap or a committed drag both resolve through the one smooth slide.
    private func cross(to target: Surface) {
        withAnimation(crossAnimation) {
            surface = target
            dragTranslation = 0
        }
    }

    /// A drag that did not pass the commit threshold — settle the panels back to the resting position.
    private func settleBack() {
        withAnimation(crossAnimation) { dragTranslation = 0 }
    }
}

// MARK: - EdgeHandle — the thin vertical grip at the screen edge nearest the other room

/// A small, restrained vertical pill at one screen edge — the affordance you tap (or drag across) to cross to
/// the other room. Monochrome (a faint capsule + a thin hairline + a directional chevron), sized so it reads as
/// a handle without competing with the camera chrome or the feed. The chevron points toward the destination
/// room (left = to the Stream, right = back to the camera), which is meaningful in both orientations, so the
/// glyph is NOT counter-rotated.
struct EdgeHandle: View {
    enum Edge { case leading, trailing }
    let edge: Edge
    let label: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(0.34))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
                Image(systemName: edge == .leading ? "chevron.left" : "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.9))
            }
            .frame(width: 22, height: 64)
        }
        .buttonStyle(.plain)
        // A hair off the very edge so it sits clear of the rounded display corner in both orientations.
        .padding(edge == .leading ? .leading : .trailing, 4)
        .accessibilityLabel(label)
        .accessibilityIdentifier(edge == .leading ? "shell-handle-to-stream" : "shell-handle-to-camera")
    }
}

// MARK: - crossDragStrip — the narrow cross-drag zone wrapped around an edge handle

/// Release thresholds for the cross-drag (see `crossDragStrip`). Named so the gesture feel has one
/// place to tune, not two literals buried in the `onEnded` handler.
private enum CrossDragThresholds {
    /// Points of horizontal finger travel that commit the cross on release even without a fling — a
    /// slow, deliberate drag past this distance flips to the other room.
    static let commitDistance: CGFloat = 90

    /// Predicted end-of-gesture horizontal travel (points) above which a quick release counts as a
    /// "fling" and commits the cross regardless of how far the finger actually moved.
    static let flingDistance: CGFloat = 220
}

extension View {
    /// Attach a horizontal cross-drag recognised ONLY within the narrow strip this handle occupies (so it
    /// never competes with the camera's gestures or the Stream feed's vertical scroll). A horizontal drag
    /// past a small distance threshold tracks the two rooms with the finger (via `translation`); on release,
    /// crossing the half-strip (or a decisive fling) commits the cross, otherwise it settles back.
    ///
    /// `minimumDistance` makes the gesture HORIZONTAL-biased: a vertical finger move (scrolling the feed near
    /// the trailing edge) won't start it, and a stationary touch falls through to the handle's tap action.
    func crossDragStrip(edge: EdgeHandle.Edge,
                        translation: Binding<CGFloat>,
                        commit: @escaping (_ shouldCross: Bool) -> Void) -> some View {
        // .highPriorityGesture (NOT .gesture): the camera's pan/zoom and the Stream feed's scroll sit under
        // this strip and were starving the cross-drag's onChanged — it fired in bursts, so the slide
        // staggered/jittered on device (the sim can't surface this; synthetic swipes emit no intermediate
        // moves — gotcha_swiftui_drag_starved_by_child_gestures). Giving the strip's drag priority lets it
        // own every move and track the finger smoothly. The 12pt minimumDistance still lets a stationary tap
        // fall through to the EdgeHandle button.
        self.highPriorityGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    // The cross direction depends on which room we're leaving: the leading (camera) handle is
                    // dragged RIGHTWARD to reveal the Stream (positive translation); the trailing (Stream)
                    // handle is dragged LEFTWARD to reveal the camera (negative translation). Clamp to the
                    // meaningful direction so an opposite drag doesn't peel the panel the wrong way.
                    let dx = value.translation.width
                    switch edge {
                    case .leading:  translation.wrappedValue = max(0, dx)
                    case .trailing: translation.wrappedValue = min(0, dx)
                    }
                }
                .onEnded { value in
                    // Commit when the finger crossed a meaningful fraction of the screen OR flung quickly.
                    let dx = value.translation.width
                    let fling = abs(value.predictedEndTranslation.width) > CrossDragThresholds.flingDistance
                    let crossed: Bool
                    switch edge {
                    case .leading:  crossed = dx > CrossDragThresholds.commitDistance || (fling && value.predictedEndTranslation.width > 0)
                    case .trailing: crossed = dx < -CrossDragThresholds.commitDistance || (fling && value.predictedEndTranslation.width < 0)
                    }
                    commit(crossed)
                }
        )
    }
}
