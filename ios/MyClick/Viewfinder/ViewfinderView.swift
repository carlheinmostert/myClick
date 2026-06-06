import SwiftUI

/// Coral trim that rides ON the shutter's TOP contour as ONE continuous contour (FIX 1). It is a
/// SINGLE unbroken path: a flat line from the left screen edge to the LEFT cap endpoint, a concentric
/// arc OVER THE TOP of the shutter to the RIGHT cap endpoint, then a flat line out to the right screen
/// edge. There is no separate `move` after the arc (which previously detached the arc from the flats
/// and produced the floating cap + the line-across-the-button fault). The flats sit at exactly the
/// endpoints' y (`flatY`), so they meet the arc tangentially with no gap, and the path never reaches
/// `center.y` — so it never crosses the button's equator. Drawn as a Shape so it can be stroked as an
/// overlay with `.allowsHitTesting(false)`; it never blocks the shutter tap.
///
/// Geometry is device-tunable (exact placement is dialled in on device):
/// - `center` is the shutter centre (rect midX, midY from the resolved anchor).
/// - `radius` is the shutter's radius (rect.width / 2).
/// - `gap` is a small concentric offset above the shutter rim (~2 — a tight hug so the cap arc wraps
///   close to the rim).
/// - `capHalfAngle` is how far around the top the cap spans from vertical (~62deg); larger = wider,
///   flatter-riding cap (the flats sit higher, hugging the upper contour). Kept < 90 so the endpoints
///   stay ABOVE the equator (flatY < center.y) and the flats never descend onto the button. When
///   `targetFlatY` is supplied (the live viewport's bottom seam), the cap angle is DERIVED from it
///   instead — see `targetFlatY`.
/// - `targetFlatY` (FIX 1) is the y the flat line should ride on: the live viewport's bottom edge,
///   computed by the caller from the displayed image's letterbox math. When non-nil and above the
///   shutter equator it OVERRIDES `capHalfAngle`: the cap half-angle is derived as
///   `acos((center.y - flatY)/ringR)` so the arc still meets the flats tangentially (one continuous
///   contour, arc bulging up, never crossing `center.y`). If the requested seam is at/below the shutter
///   equator (or the ring can't reach it), it falls back to `capHalfAngle` so the contour stays a
///   valid up-bulging cap above the button.
/// Captures the shutter button's actual on-screen frame so the coral trim can anchor to it rather
/// than a guessed offset (CHANGE 3) — the same anchorPreference -> overlay-coordinate-space pattern
/// ReviewView uses for the folder/trash targets. The shutter Button tags itself with an
/// .anchorPreference(bounds); the overlay resolves it against its own coordinate space.
private struct ShutterCenterKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct ShutterTrim: Shape {
    var center: CGPoint
    var radius: CGFloat
    var gap: CGFloat = 2              // concentric offset above the shutter rim — tight hug (device-tunable)
    var capHalfAngle: CGFloat = 62    // degrees from vertical that the cap spans on each side (device-tunable)
    /// FIX 1: the y the flat line should ride on — the live viewport's bottom seam, passed by the
    /// caller. When non-nil and valid (strictly above the shutter equator and reachable by the ring),
    /// the cap half-angle is derived from it so the flats land on the seam; otherwise `capHalfAngle`
    /// is used as the fallback.
    var targetFlatY: CGFloat? = nil

    /// The effective cap half-angle in DEGREES. When `targetFlatY` is a valid seam above the equator
    /// and within the ring's reach, derive it as `acos((center.y - flatY)/ringR)` so the arc meets the
    /// flats tangentially at that y; otherwise fall back to the tunable `capHalfAngle`. Clamped so the
    /// derived angle stays strictly below 90deg (endpoints above the equator) — if the seam is at/below
    /// the shutter centre, or so close to the top that it would invert, we keep the fallback cap so the
    /// contour is always a valid up-bulging cap above the button.
    func effectiveCapHalfAngleDegrees(ringR: CGFloat) -> CGFloat {
        guard let flatY = targetFlatY, ringR > 0 else { return capHalfAngle }
        let dy = center.y - flatY                       // how far the seam sits ABOVE the shutter centre
        // Reject seams at/below the equator (dy <= 0) and seams the ring can't reach (dy >= ringR, which
        // would push the flats above the apex and invert the cap). Keep a hair of margin so cos stays in
        // (0, 1) and the endpoints stay strictly above the equator.
        guard dy > 0.5, dy < ringR - 0.001 else { return capHalfAngle }
        let ratio = min(0.9999, max(0.0001, dy / ringR))
        return acos(ratio) * 180 / .pi
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let ringR = radius + gap
        let effCapDeg = effectiveCapHalfAngleDegrees(ringR: ringR)
        let capRad = effCapDeg * .pi / 180
        // The cap endpoints sit ABOVE the centre, near the shutter top:
        //   x = center.x -/+ ringR*sin(capHalfAngle),  y = center.y - ringR*cos(capHalfAngle).
        // The flat lines run in from the screen edges at EXACTLY that y (`flatY`) and END exactly at
        // those x's, so each flat meets the arc tangentially with no gap. Because the cap angle is < 90,
        // cos > 0 so flatY < center.y: the whole contour stays above the button's equator and never
        // crosses it. When `targetFlatY` drove the derivation, `flatY` lands exactly on the requested
        // viewport seam.
        let cosHalf = cos(capRad)
        let sinHalf = sin(capRad)
        let flatY = center.y - ringR * cosHalf
        let leftEnd = CGPoint(x: center.x - ringR * sinHalf, y: flatY)
        // ONE continuous path: left-edge flat -> left endpoint -> arc over the TOP -> right endpoint
        // -> right-edge flat. No `move` after the first, so it is a single unbroken contour.
        p.move(to: CGPoint(x: rect.minX, y: flatY))
        p.addLine(to: leftEnd)
        // Concentric arc over the TOP between the endpoints. In the view's y-DOWN space, `addArc`
        // places its start point at (center + ringR*(cos(start), sin(start))). For that start point to
        // land EXACTLY on `leftEnd = (cx - ringR*sin(cap), cy - ringR*cos(cap))` we need
        // start = 270deg - capHalfAngle (and end = 270deg + capHalfAngle lands on the mirror-image
        // right endpoint at (cx + ringR*sin(cap), flatY)) — so no spoke is inserted between the flat
        // and the arc; the right flat then runs from that endpoint out to rect.maxX. The topmost
        // point is at 270deg, which lies
        // BETWEEN start and end; in this y-down space `clockwise: false` sweeps the SHORT way through
        // 270deg (up-left -> top -> up-right) so the arc bulges UP and never reaches center.y.
        // (`clockwise: true` would sweep the long way UNDER the button — confirmed by ShutterTrimTests.)
        p.addArc(center: center,
                 radius: ringR,
                 startAngle: .degrees(270 - Double(effCapDeg)),
                 endAngle: .degrees(270 + Double(effCapDeg)),
                 clockwise: false)
        // Right flat segment continues from the right endpoint out to the screen edge — same subpath.
        p.addLine(to: CGPoint(x: rect.maxX, y: flatY))
        return p
    }
}

/// Live coral markers over the recognised faces in the viewfinder (the "trust display"). For each
/// recognised face it maps the face rect (image-pixel coords) to the on-screen scaledToFit rect via
/// `faceOverlayRect` (the SAME mapping the review screen uses), then draws a thin coral rounded-rect
/// outline hugging the face and the person's name in coral just below it, with a subtle dark backing
/// for legibility. Restrained on purpose (thin line, small label) so several recognised faces don't
/// clutter. `.allowsHitTesting(false)` so it never intercepts the shutter tap. This is overlay UI over
/// already-computed per-frame data — it adds NO detection or embedding to the frame loop, and is never
/// baked into the saved photo.
private struct RecognisedFaceOverlay: View {
    let faces: [RecognisedFace]
    let imageSize: CGSize

    var body: some View {
        GeometryReader { proxy in
            let display = proxy.size
            ForEach(Array(faces.enumerated()), id: \.offset) { _, face in
                let r = faceOverlayRect(faceRect: face.rect, imageSize: imageSize, in: display)
                // Thin coral outline hugging the face (a soft rounded rect, not a per-frame contour).
                RoundedRectangle(cornerRadius: min(r.width, r.height) * 0.18, style: .continuous)
                    .stroke(Color.brandAccent, lineWidth: 2)
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
                // Name in coral, small, just below the box, with a subtle dark backing for legibility.
                if !face.name.isEmpty {
                    Text(face.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.brandAccent)
                        .lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.45), in: Capsule())
                        .fixedSize()
                        .position(x: r.midX, y: r.maxY + 12)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

struct ViewfinderView: View {
    @ObservedObject var model: ViewfinderModel
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings
    @State private var showError = false
    @State private var showReview = false
    // Async pipeline (issue #40): opacity of the white shutter-blink overlay. Driven by `model.shutterFlash`
    // (bumped at the press instant): we snap it to ~0.85 and animate back to 0, so every press gives an
    // immediate, loud blink the moment the button is tapped — decoupled from the deferred obscure pass.
    @State private var flashOpacity: Double = 0
    // On iPhone the vertical size class is `.compact` in BOTH landscapes and `.regular` in portrait,
    // so it is the reliable landscape signal here. In landscape we reflow the camera controls to a
    // trailing vertical bar (Apple-Camera style); portrait keeps the original bottom bar untouched.
    @Environment(\.verticalSizeClass) private var vSizeClass

    /// The shutter button — identical internals in both layouts, including the anchorPreference that
    /// publishes its real on-screen frame for the coral trim (portrait) and so its geometry stays
    /// consistent. Factored out so the portrait bottom bar and the landscape trailing bar share it.
    @ViewBuilder private var shutterButton: some View {
        Button { model.shutter() } label: {
            Circle().fill(.white).frame(width: 72, height: 72)
                .overlay(Circle().stroke(.black.opacity(0.2), lineWidth: 2))
        }
        // Publish the shutter's real frame so the coral trim hugs it on any device (CHANGE 3).
        .anchorPreference(key: ShutterCenterKey.self, value: .bounds) { $0 }
    }

    /// The flip-camera button — shared by both layouts. Disabled WHILE a switch is reconfiguring the
    /// session (camera-flip jam fix, issue #4) so a rapid double-tap can't churn the swap mid-flight;
    /// `CameraSession` also drops the second tap at the source, this just reflects busy in the chrome.
    @ViewBuilder private var flipButton: some View {
        Button { model.flipCamera() } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.title2).foregroundStyle(.white).frame(width: 56, height: 56)
                // Counter-rotate the glyph (not the button frame) so it stays upright in landscape.
                .rotationEffect(model.glyphRotation)
                .animation(.easeInOut(duration: 0.25), value: model.glyphRotation)
        }
        .disabled(model.isSwitching)
    }

    /// Live-detection PREVIEW toggle (issue #5, Option A). A small persistent icon button in the
    /// chrome, one-handed reachable, sat opposite the flip button so the shutter stays centred. ON
    /// (default) draws the realtime "trust display" overlay; OFF drops only that preview pass to remove
    /// the slight shutter lag. It is NOT a Normal Mode and never disables obscuring — the post-shutter
    /// pipeline always obscures strangers (see the persistent "Live off — strangers still hidden"
    /// indicator below). The glyph counter-rotates like the flip button so it stays upright.
    @ViewBuilder private var livePreviewButton: some View {
        Button { model.toggleLivePreview() } label: {
            Image(systemName: model.livePreviewEnabled
                  ? "viewfinder.circle.fill"
                  : "viewfinder.circle")
                .font(.title2)
                .foregroundStyle(model.livePreviewEnabled ? Color.brandAccent : .white)
                .frame(width: 56, height: 56)
                .rotationEffect(model.glyphRotation)
                .animation(.easeInOut(duration: 0.25), value: model.glyphRotation)
        }
        .accessibilityLabel("Live preview")
        .accessibilityValue(model.livePreviewEnabled ? "On" : "Off")
        .accessibilityHint("Turns the live face-detection preview on or off. Photos are always obscured at capture either way.")
    }

    var body: some View {
        let isLandscape = vSizeClass == .compact
        ZStack {
            Color.black.ignoresSafeArea()
            if let img = model.displayImage {
                Image(decorative: img, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    // Live "trust display": a restrained coral outline + name on each recognised face,
                    // so the user sees recognition working BEFORE the shutter. SwiftUI overlay only —
                    // these markers are NEVER written into the saved photo (the shutter saves the
                    // obscured CGImage with no overlays). Non-hit-testing so it never blocks the shutter.
                    .overlay {
                        // Live "trust display" overlay — drawn only while the live-detection preview is
                        // ON (issue #5, Option A). When OFF, `recognisedFaces` is already cleared by the
                        // model; gating here too keeps the intent explicit. Either way these markers are
                        // never baked into the saved photo.
                        if model.livePreviewEnabled {
                            RecognisedFaceOverlay(
                                faces: model.recognisedFaces,
                                imageSize: CGSize(width: img.width, height: img.height))
                        }
                    }
                    // Full-bleed the live preview so scaledToFit fits the WHOLE screen, matching the
                    // black background's .ignoresSafeArea(). Without this the preview is confined to the
                    // safe area AND pushed below the NavigationStack nav bar; in landscape (a short
                    // screen) that inset shrank the 4:3 frame badly (build 52 fix). 4:3 in a wide screen
                    // is still pillarboxed on the sides (we keep .fit, never crop, so no face is hidden).
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
            } else {
                // Fail-closed: show nothing recognisable until a processed (safe) frame exists.
                ProgressView().tint(.white)
            }
            // Controls live in ONE fixed bottom bar in BOTH orientations (build 53). The interface
            // rotates with the device, so the bar stays at the gravity-bottom and the glyphs stay
            // upright on their own; the shutter no longer "flies" to the trailing edge the way the
            // build-49 landscape reflow made it (Carl: the moving shutter was disconcerting — mirror
            // Apple's "the controls don't jump around" feel). The whole-frame preview (build 52) is
            // unchanged. `isLandscape` is still read below to keep the portrait-tuned coral trim
            // portrait-only.
            VStack {
                Spacer()
                HStack {
                    flipButton
                    Spacer()
                    shutterButton
                    Spacer()
                    livePreviewButton   // sits opposite the flip button, keeping the shutter centred
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 40)
            }
        }
        // Coral trim that caps over the shutter's TOP contour (CHANGE 3). Anchored to the shutter
        // Button's ACTUAL frame (resolved from ShutterCenterKey into the overlay's coordinate space)
        // rather than a guessed offset, so the cap hugs the real shutter on any device. Non-hit-testing
        // so it never intercepts the shutter tap; the flat lines ride near the top contour and the
        // concentric cap bulges over the top, rather than crossing the shutter's middle. Geometry
        // constants are device-tunable.
        .overlayPreferenceValue(ShutterCenterKey.self) { anchor in
            GeometryReader { proxy in
                // The coral ShutterTrim is tuned for PORTRAIT — it caps the shutter's TOP and rides
                // the live-viewport BOTTOM seam. That geometry is meaningless when the shutter sits on
                // the trailing edge in landscape, so we omit it there (the plain white shutter circle
                // with its existing stroke stands alone). Trailing-edge trim is a future refinement.
                if !isLandscape, let anchor {
                    let rect = proxy[anchor]
                    // FIX 1: the flat line should ride on the LIVE viewport's bottom edge, not on a
                    // shutter-derived y. The live image is shown `scaledToFit` in this same overlay
                    // space, so compute its drawn bottom seam from its pixel size + the overlay size
                    // and hand it to the trim as `targetFlatY`. The trim derives the cap angle from it
                    // (and falls back to its tunable cap if the seam is at/below the shutter equator).
                    // If no frame is displayed yet, leave it nil so the trim uses its fallback cap.
                    let seamY: CGFloat? = model.displayImage.map {
                        fittedImageBottomY(imageSize: CGSize(width: $0.width, height: $0.height),
                                           in: proxy.size)
                    }
                    ShutterTrim(center: CGPoint(x: rect.midX, y: rect.midY),
                                radius: rect.width / 2,
                                targetFlatY: seamY)
                        .stroke(Color.brandAccent, lineWidth: 2.5)
                }
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            Text(BuildInfo.label + (model.lastCaptureMs.map { "  \($0)ms" } ?? ""))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(0.4), in: Capsule())
                // Text labels are NOT counter-rotated (build 56, Carl: text labels shouldn't rotate);
                // only icon glyphs (e.g. the flip-camera button) spin to stay upright.
                .padding(.trailing, 14).padding(.bottom, 52)
        }
        // DIAGNOSTIC camera-state readout (camera-flip jam fix, issue #4). Gated behind BOTH the
        // MYCLICK_DEVELOPER compile flag AND the runtime Settings > Developer toggle (`showCaptureDebug`,
        // the same one the enrolment debug readout uses), so it is OFF by default and only appears when
        // Carl turns the readout on. Top-leading so it never overlaps the shutter/flip (bottom) or the
        // review/processing pills (top-centre). Reads e.g. "cam back/back right"; after the recover-on-
        // failure + debounce fixes, flipping should toggle front<->back cleanly and never stick on front.
        // Compiled out of a shipped App Store release (the public config omits MYCLICK_DEVELOPER).
        #if MYCLICK_DEVELOPER
        .overlay(alignment: .topLeading) {
            if settings.showCaptureDebug {
                Text("cam \(model.debugCamera.isEmpty ? "--" : model.debugCamera)")
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.4), in: Capsule())
                    .padding(.leading, 14).padding(.top, 8)
                    .allowsHitTesting(false)
            }
        }
        #endif
        // Persistent indicator while the live-detection preview is OFF (issue #5, Option A). The live
        // overlay is gone, so this makes the protection state unambiguous: obscuring STILL runs after
        // the shutter. Deliberately worded so it never reads as "no protection" — this is faster
        // shutter, still protected, NOT a Normal Mode. A text label, so it is not counter-rotated
        // (build 56 rule). Offset below the "to review" pill's row so the two never overlap.
        .overlay(alignment: .top) {
            if !model.livePreviewEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash")
                    Text("Live off - strangers still hidden")
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(.top, queue.count > 0 ? 52 : 8)
            }
        }
        .overlay(alignment: .top) {
            if queue.count > 0 {
                Button {
                    showReview = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "photo.stack")
                        Text("\(queue.count)").monospacedDigit()
                    }
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.brandAccent, in: Capsule())
                    // Icon + count only (issue #9, Carl: drop "to review"). Now that the pill is a glyph
                    // plus a bare number — no prose label — it counter-rotates with the rest of the chrome
                    // to stay upright in both orientations, consistent with the build-56 rule (glyphs
                    // rotate, text labels don't) and the flip-camera / People / gear glyphs.
                    .rotationEffect(model.glyphRotation)
                    .animation(.easeInOut(duration: 0.25), value: model.glyphRotation)
                }
                .padding(.top, 8)
            }
        }
        // Async pipeline (issue #40): the immediate shutter BLINK. A full-bleed white flash that snaps
        // in and eases out the instant the shutter is pressed (`model.shutterFlash` bumps), so the press
        // is acknowledged loudly the moment it happens — before any processing. Non-hit-testing so it
        // never blocks a follow-up press (rapid fire).
        .overlay {
            Color.white
                .opacity(flashOpacity)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .onChange(of: model.shutterFlash) { _, _ in
            flashOpacity = 0.85
            withAnimation(.easeOut(duration: 0.22)) { flashOpacity = 0 }
        }
        // A quiet "processing N" hint while deferred obscure passes are in flight (issue #40), so the
        // photographer can see work is happening in the background without it blocking the next shot.
        // Sits below the review-count pill's row. Hidden when nothing is processing.
        .overlay(alignment: .top) {
            if model.processingCount > 0 {
                HStack(spacing: 6) {
                    ProgressView().tint(.white).scaleEffect(0.7)
                    Text("Processing \(model.processingCount)").monospacedDigit()
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(.top, queue.count > 0 ? 52 : 8)
            }
        }
        .fullScreenCover(isPresented: $showReview) {
            ReviewView(queue: queue, settings: settings)
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: model.lastError) { _, newValue in showError = (newValue != nil) }
        .alert("Capture failed", isPresented: $showError) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
    }
}
