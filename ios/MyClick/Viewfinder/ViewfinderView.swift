import SwiftUI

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

    /// The shutter button — identical internals in both layouts. Factored out so the portrait bottom
    /// bar and the landscape trailing bar share it.
    @ViewBuilder private var shutterButton: some View {
        Button { model.shutter() } label: {
            Circle().fill(.white).frame(width: 72, height: 72)
                .overlay(Circle().stroke(.black.opacity(0.2), lineWidth: 2))
        }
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

    /// The "to review" pill — a glyph plus the bare queue count (issue #9). It now lives at the
    /// shutter's bottom-right corner rather than at the top of the screen (issue #71), so it reads as
    /// part of the shutter cluster. Icon + count only, so it counter-rotates with the rest of the
    /// chrome to stay upright in both orientations (build-56 rule: glyphs rotate, text labels don't).
    @ViewBuilder private var reviewPill: some View {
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
            .rotationEffect(model.glyphRotation)
            .animation(.easeInOut(duration: 0.25), value: model.glyphRotation)
        }
        .accessibilityLabel("Review queue")
        .accessibilityValue("\(queue.count) to review")
    }

    var body: some View {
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
            // unchanged.
            VStack {
                Spacer()
                HStack {
                    flipButton
                    Spacer()
                    // The shutter, with the "to review" pill tucked at its bottom-right (issue #71).
                    // The pill overlays the shutter's trailing/bottom corner so it reads as belonging
                    // to the shutter rather than floating at the top of the screen.
                    shutterButton
                        .overlay(alignment: .bottomTrailing) {
                            if queue.count > 0 { reviewPill.offset(x: 8, y: 8) }
                        }
                    Spacer()
                    livePreviewButton   // sits opposite the flip button, keeping the shutter centred
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 40)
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
        // (build 56 rule). The "to review" pill now sits by the shutter (issue #71), so this can sit at
        // the top edge without colliding with it.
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
                .padding(.top, 8)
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
