import SwiftUI

/// Live white markers over the recognised faces in the viewfinder (the "trust display"). For each
/// recognised face it maps the face rect (image-pixel coords) to the on-screen scaledToFit rect via
/// `faceOverlayRect` (the SAME mapping the review screen uses), then draws a thin white rounded-rect
/// outline hugging the face and the person's name in white just below it, with a subtle dark backing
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
                // Thin white outline hugging the face (a soft rounded rect, not a per-frame contour).
                // No coral anywhere (issue #135): the trust-display markers are white, not coral.
                RoundedRectangle(cornerRadius: min(r.width, r.height) * 0.18, style: .continuous)
                    .stroke(Color.white, lineWidth: 2)
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
                // Name in white, small, just below the box, with a subtle dark backing for legibility.
                if !face.name.isEmpty {
                    Text(face.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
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

    /// The shutter button — identical internals in both layouts. Factored out so the portrait bottom
    /// bar and the landscape trailing bar share it.
    @ViewBuilder private var shutterButton: some View {
        Button {
            Haptics.shutter()   // a firmer "you took the shot" tap (issue #100)
            model.shutter()
        } label: {
            Circle().fill(.white).frame(width: 72, height: 72)
                .overlay(Circle().stroke(.black.opacity(0.2), lineWidth: 2))
        }
    }

    /// The flip-camera button — shared by both layouts. Disabled WHILE a switch is reconfiguring the
    /// session (camera-flip jam fix, issue #4) so a rapid double-tap can't churn the swap mid-flight;
    /// `CameraSession` also drops the second tap at the source, this just reflects busy in the chrome.
    @ViewBuilder private var flipButton: some View {
        Button {
            Haptics.tap()   // light tap on the camera flip (issue #100)
            model.flipCamera()
        } label: {
            Image(systemName: "arrow.triangle.2.circlepath.camera")
                .font(.title2).foregroundStyle(.white)
                // Counter-rotate the glyph (not the button frame) so it stays upright in landscape.
                // IMPORTANT: rotate BEFORE constraining to the 56x56 box (issue #134). The flip glyph
                // (`arrow.triangle.2.circlepath.camera`) is wider than it is tall; if the frame is
                // applied first, layout reserves the UNROTATED box, and a 90-degree counter-rotation in
                // landscape pushes the glyph's bounding box past 56pt so the ancestor clips its edges.
                // Applying `.rotationEffect` first lets the fixed square frame measure the ROTATED glyph
                // and centre it without clipping, in any orientation.
                .rotationEffect(model.glyphRotation)
                .animation(.easeInOut(duration: 0.25), value: model.glyphRotation)
                .frame(width: 56, height: 56)
        }
        .disabled(model.isSwitching)
    }

    /// The round light box button (issue #9 / #40) — the standard camera-roll affordance, parked in the
    /// bottom-right CORNER of the viewfinder (Carl's hotfix: thumb-reachable, distinct from the shutter).
    /// Its background is a circular thumbnail of the last finished capture — ALREADY OBSCURED, never the
    /// raw original (`ViewfinderModel.lastThumbnail`), so no unblurred stranger ever shows on the camera
    /// screen — with a neutral glyph until the first capture resolves.
    ///
    /// Progress is a DETERMINATE ring traced around the rim: it fills as photos finish (ready out of
    /// ready+processing) and gently rotates while any capture is still in flight, then completes and goes
    /// still once nothing is processing — so a glance reads both "how far along" and, via the badge, the
    /// exact ready count. The circular thumbnail is orientation-invariant and the count is text, so
    /// nothing here counter-rotates (build-56 rule: text labels don't rotate). Tapping opens the review
    /// screen (cooking placeholders and failed cards review fine — both are non-saveable, guarded states).
    ///
    /// `ready` is the truly-reviewable count (`queue.readyCount`), NOT `queue.count`: the latter also
    /// holds the in-flight placeholders that `processingCount` already tracks, so using it would
    /// double-count a cooking shot (badge says "1 ready" at 0 done, ring shows half-full at 0%).
    @ViewBuilder private var reviewPill: some View {
        let d: CGFloat = 56
        let ready = queue.readyCount
        let processing = model.processingCount
        let total = ready + processing
        // Done-fraction of the current burst, with `ready` and `processing` disjoint. The ring is shown
        // only while processing; the sweep is floored to a small sliver so there is always a visible
        // moving segment (a "just started" comet) even at zero done, growing to a full ring as shots land.
        let fraction = total > 0 ? Double(ready) / Double(total) : 1.0
        Button {
            showReview = true
        } label: {
            ZStack {
                // Background: the obscured thumbnail, or a neutral glyph until the first capture resolves.
                Group {
                    if let thumb = model.lastThumbnail {
                        Image(decorative: thumb, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            Color.black.opacity(0.55)
                            Image(systemName: "photo.stack").foregroundStyle(.white)
                        }
                    }
                }
                .frame(width: d, height: d)
                .clipShape(Circle())
                // Thin white rim so the circle reads against any scene.
                Circle().stroke(.white.opacity(0.9), lineWidth: 2)
                    .frame(width: d, height: d)
                // Determinate progress ring — only while work is in flight.
                if processing > 0 {
                    let sweep = max(0.06, fraction)
                    TimelineView(.animation) { tl in
                        // Continuous gentle rotation (~1.4s/turn) so the arc "chases" the rim while busy.
                        let spin = tl.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 1.4) / 1.4 * 360
                        Circle()
                            .trim(from: 0, to: sweep)
                            .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .frame(width: d + 6, height: d + 6)
                            .rotationEffect(.degrees(-90 + spin))   // start at the top, then rotate
                    }
                }
                // Ready-count badge, only when something is actually ready to open.
                if ready > 0 {
                    Text("\(ready)").monospacedDigit()
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.black.opacity(0.7), in: Capsule())
                        .offset(x: d * 0.34, y: d * 0.34)
                }
            }
            .frame(width: d + 10, height: d + 10)
        }
        .accessibilityLabel("Review queue")
        .accessibilityValue(processing > 0
            ? "\(ready) ready to review, \(processing) still processing"
            : "\(ready) ready to review")
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let img = model.displayImage {
                Image(decorative: img, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    // Live "trust display": a restrained white outline + name on each recognised face,
                    // so the user sees recognition working BEFORE the shutter. SwiftUI overlay only —
                    // these markers are NEVER written into the saved photo (the shutter saves the
                    // obscured CGImage with no overlays). Non-hit-testing so it never blocks the shutter.
                    .overlay {
                        // Live "trust display" overlay — the realtime preview pass always runs (the
                        // on/off toggle was removed), so these recognised-face markers are always drawn.
                        // They are never baked into the saved photo.
                        RecognisedFaceOverlay(
                            faces: model.recognisedFaces,
                            imageSize: CGSize(width: img.width, height: img.height))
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
            // unchanged.
            VStack {
                Spacer()
                HStack {
                    flipButton
                    Spacer()
                    shutterButton
                    Spacer()
                    // A spacer the size of the flip button keeps the shutter centred now that the
                    // live-preview toggle (which used to sit opposite the flip) has been removed.
                    Color.clear.frame(width: 56, height: 56)
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 40)
            }
            // The round light box button, parked in the bottom-right CORNER of the viewfinder (Carl's
            // hotfix: thumb-reachable, distinct from the shutter). Tapping it opens the review screen.
            // Shown whenever anything is ready to review OR still processing, so the photographer can
            // watch a burst land — the progress ring fills as shots finish — right inside the button;
            // there is no separate on-screen processing indicator.
            .overlay(alignment: .bottomTrailing) {
                if queue.count > 0 || model.processingCount > 0 {
                    reviewPill
                        .padding(.trailing, 20)
                        .padding(.bottom, 40)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Build-number readout, bottom-right, in a small monospaced font (issue #71: ~40% smaller
            // than the prior .caption2 ~11pt). The shutter latency ("120ms") is a timing diagnostic, so
            // it is appended ONLY when the Developer "Shutter latency" toggle is on (default OFF); the
            // plain build number shows on its own otherwise.
            let latency = settings.showShutterLatency
                ? (model.lastCaptureMs.map { "  \($0)ms" } ?? "")
                : ""
            Text(BuildInfo.label + latency)
                .font(.system(size: 7, weight: .regular, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.black.opacity(0.4), in: Capsule())
                // Text labels are NOT counter-rotated (build 56, Carl: text labels shouldn't rotate);
                // only icon glyphs (e.g. the flip-camera button) spin to stay upright.
                .padding(.trailing, 14).padding(.bottom, 52)
        }
        // DIAGNOSTIC camera-state readout (camera-flip jam fix, issue #4). Gated behind BOTH the
        // MYCLICK_DEVELOPER compile flag AND its OWN runtime Settings > Developer toggle
        // (`showCameraDiagnostic`, issue #102), separate from the capture-quality readout toggle, so the
        // camera diagnostic can be switched on by name when a camera-flip issue recurs. OFF by default;
        // only appears when Carl turns it on. Top-leading so it never overlaps the shutter/flip or the
        // light box pill (both bottom). Reads e.g. "cam back/back right"; after the
        // recover-on-failure + debounce fixes, flipping should toggle front<->back cleanly and never
        // stick on front. Compiled out of a shipped App Store release (the public config omits
        // MYCLICK_DEVELOPER).
        #if MYCLICK_DEVELOPER
        .overlay(alignment: .topLeading) {
            if settings.showCameraDiagnostic {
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
        // The in-flight processing count is now shown by the round light box button (bottom-right) as a
        // determinate progress ring that fills as shots finish, so there is no separate "processing N"
        // hint here — progress and the ready count live on the button, no banner competing for attention.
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
