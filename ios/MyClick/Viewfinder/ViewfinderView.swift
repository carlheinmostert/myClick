import SwiftUI
import RecognitionKit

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
    // Placeholder affordance for the future "Clicks" feature (issue #71). The icon ships now to signal the
    // shared-face-data direction; tapping it just shows a "coming soon" note. No Clicks feature is built yet —
    // that is a separate, larger track. Moved here off the old system nav bar in Layer 1 (floating tool pill).
    @State private var showClicksComingSoon = false
    // `showReview` now lives on the model (so the app-level nav bar can hide while the Light Table is up).
    // Async pipeline (issue #40): opacity of the white shutter-blink overlay. Driven by `model.shutterFlash`
    // (bumped at the press instant): we snap it to ~0.85 and animate back to 0, so every press gives an
    // immediate, loud blink the moment the button is tapped — decoupled from the deferred obscure pass.
    @State private var flashOpacity: Double = 0
    /// Monotonic open counter for the Light Table surface. Each open bumps it, and it is the `.id(...)` of
    /// the `LightTableView` below — so SwiftUI tears down the old surface and stands up a BRAND-NEW one on
    /// every reopen, with fresh @State (`activated == false`, `switchingOff == false`). Without this the
    /// view was reused across close → reopen with STALE state: it came back already powered-down and
    /// invisible (the reopen-blank regression that only an app restart cleared). The fresh identity
    /// guarantees `onAppear` → `playActivation()` re-warms it every time.
    @State private var lightTableOpenCount = 0

    /// THE DEVICE-TRUE SAFE-AREA INSETS, captured at the viewfinder ROOT where they are still real (issue #153
    /// items 12 + 14 — the loupe-chrome-invisible / handle-misplaced device bug). The Light Table is presented
    /// as a `.overlay` on this view, and that overlay RESPECTS the safe area; a GeometryReader nested INSIDE the
    /// overlay (the table's own body reader, and the loupe one level below that) reports `safeAreaInsets == .zero`
    /// ON DEVICE (the parent already consumed the safe area) — while the SIMULATOR's reader reports the real
    /// insets, which is why every sim rig showed the loupe chrome correctly and the device hid it. We read the
    /// insets HERE, at the root, via a background GeometryReader that `.ignoresSafeArea()`s (so the reader expands
    /// to the full glass and reports the TRUE insets on device too), and thread them down into `LightTableView` →
    /// the loupe, so the loupe's exit xmark + frame chip + film region inset by the REAL safe edges on a real
    /// device instead of collapsing under the Dynamic Island.
    // Seeded with a realistic modern-iPhone estimate (Dynamic Island top, home-indicator bottom) rather than
    // zero, so the FIRST render already has a sane value. The root reader below overwrites it with the device-
    // true insets on appear. Layer 1 made `pillSafeFrame` inset its top by this value to keep the tool pill below
    // the island; a zero seed would let the pill's top guard read 0 for one frame and twitch on launch, so we
    // start from a close estimate and let the reader correct it (imperceptibly) within the first layout pass.
    @State private var deviceSafeArea: EdgeInsets = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)

    /// THE DEVICE-TRUE SCREEN SIZE, captured at the same viewfinder ROOT as `deviceSafeArea` (issue #153 item 22
    /// — the loupe horizontal-overflow device bug). The loupe's own nested GeometryReader doesn't only lie about
    /// the safe area on device — it inflates the WIDTH ~45% (`-LoupeDiagnostic` caught `583.5` where the glass is
    /// `~402`), so the photo mis-centred and the exit disc ran off the right edge. The root reader (which
    /// `.ignoresSafeArea()`s) reports the TRUE glass size on device too, so we stash it here and thread it into
    /// the loupe alongside the insets; the loupe lays out against THIS, not its inflated nested reader. Defaults
    /// to `.zero` so non-host callers fall back to the nested reader (the sim path).
    @State private var deviceScreenSize: CGSize = .zero

    /// The shutter button — identical internals in both layouts. Factored out so the portrait bottom
    /// bar and the landscape trailing bar share it.
    @ViewBuilder private var shutterButton: some View {
        Button {
            // The TACTILE shutter cue fires INSIDE `model.shutter()` through the single `ShutterFeedback`
            // seam (issue #153 item 55 revert) — not here — so there is exactly ONE haptic trigger, fired
            // synchronously at the press. The audible cue is iOS's own `capturePhoto` shutter sound, which the
            // model grabs SYNCHRONOUSLY at the press (the proven path), so it tracks the press and never trails.
            // The button just commits the press; the model owns the cue and the synchronous grab.
            model.shutter()
        } label: {
            Circle().fill(.white).frame(width: 72, height: 72)
                .overlay(Circle().stroke(.black.opacity(0.2), lineWidth: 2))
        }
        // Stable id so the shutter-feedback rig (item 55) can real-tap the actual button rapidly and assert
        // the synchronous-feedback contract from the event log. Inert in production (no behaviour attached).
        .accessibilityIdentifier("viewfinder.shutter")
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

    /// The round light box button (issue #9 / #40 / #153) — the standard camera-roll affordance, parked in
    /// the bottom-right CORNER of the viewfinder (Carl's hotfix: thumb-reachable, distinct from the shutter).
    /// Its background is a circular thumbnail of the last finished capture — ALREADY OBSCURED, never the
    /// raw original (`ViewfinderModel.lastThumbnail`), so no unblurred stranger ever shows on the camera
    /// screen — with a neutral glyph until the first capture resolves.
    ///
    /// Progress is a DETERMINATE 360° progress bar traced around the rim: it starts empty at the top and
    /// fills clockwise as photos in the current processing batch finish (ready out of ready+processing),
    /// completing and fading out once nothing is processing — so a glance reads "how far along this batch
    /// is" while the badge reads the exact on-table total. The PICTURE rolls with the phone: the thumbnail
    /// counter-rotates by `model.glyphRotation` (the device-driven angle that also keeps the flip glyph
    /// upright) so the captured scene stays visually upright in landscape — reversing the earlier build-56
    /// "orientation-invariant circle" rule, which left a sideways-printed photo on the button. The round
    /// frame and rim stay fixed (the circle is orientation-symmetric); the count BADGE is text and stays
    /// upright (text labels don't rotate), and the ring is a full circle so it is orientation-agnostic.
    /// Tapping opens the review screen (cooking placeholders and failed cards review fine — both are
    /// non-saveable, guarded states).
    ///
    /// The BADGE shows the SHARED on-table count (`model.onTableCount`) — the persistent Light Table pocket
    /// (`visibleFrames`) PLUS any captured-but-still-processing placeholders — so it jumps to the full total
    /// the instant shots are fired and decrements only on shred / develop. The SAME number drives the Light
    /// Table's own `/ total`, so the badge and the table always agree (issue #153 / wave-lt-count). The ring
    /// fraction is separately driven by the in-memory burst (`queue.readyCount` out of ready +
    /// `processingCount`) — it tracks the current batch's PROGRESS, not the on-table total.
    private var reviewCount: Int { model.onTableCount }

    // MARK: - floating nav chips (People / Clicks / Settings)

    /// Match threshold for the enrolment-side RosterListView pipeline. Production reads the calibrated
    /// `Matcher.defaultThreshold` constant via RecognitionConfig; developer builds read the live Settings >
    /// Developer slider override so enrolment matching tracks the same value as the camera. Dev branch compiled
    /// out of release. Moved here from MyClickApp in Layer 1 (floating tool pill) along with the nav chips.
    private var rosterMatchThreshold: Double {
        #if MYCLICK_DEVELOPER
        settings.effectiveMatchThreshold
        #else
        RecognitionConfig.default.matchThreshold
        #endif
    }

    /// One circular floating nav chip — the visual language of the pill's tool button (a ~36pt translucent
    /// circle, faint white stroke) wrapping a white SF Symbol that counter-rotates by `model.glyphRotation` so
    /// it stays upright as the device turns (the build-56 glyph rule). Takes the glyph name and the label as
    /// content so People / Clicks / Settings share one look; the caller wraps it in a NavigationLink or Button.
    @ViewBuilder private func navChip(_ systemName: String) -> some View {
        ZStack {
            Circle()
                .fill(.white.opacity(0.14))
                .overlay(Circle().stroke(.white.opacity(0.30), lineWidth: 1))
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .rotationEffect(model.glyphRotation)
                .animation(.easeInOut(duration: 0.25), value: model.glyphRotation)
        }
        .frame(width: 36, height: 36)
    }

    /// The FLOATING, FIXED (non-draggable) nav cluster — People / Clicks / Settings — rendered as an overlay
    /// inside the viewfinder (Layer 1, floating tool pill). It REPLACES the old system nav bar, which sat above
    /// the draggable FloatingToolPill and ate the pill's touches when the pill was dragged into the top band,
    /// trapping it across launches. These chips don't drag; they sit top-trailing below the Dynamic Island
    /// where the old cluster sat, and they render BELOW the pill overlay (see the modifier order in `body`) so
    /// the draggable pill is always on top and can never be trapped under them. Hidden while the Light Table
    /// review surface is up, exactly as the old nav bar was (via the same `showReview` toggle).
    @ViewBuilder private var navChips: some View {
        HStack(spacing: 10) {
            NavigationLink {
                RosterListView(
                    store: model.store,
                    // Production: the calibrated `Matcher.defaultThreshold` constant via RecognitionConfig.
                    // Developer builds: the live Settings > Developer slider override, so enrolment-side
                    // matching tracks the same value the camera uses. The override branch is compiled out
                    // of release.
                    pipeline: DefaultRecognitionPipeline(threshold: rosterMatchThreshold),
                    onChange: { model.refreshRoster() }
                )
            } label: {
                navChip("person.2")
            }
            .accessibilityLabel("People")

            // "Clicks" entry point (issue #71). Placeholder only — tapping it shows a "coming soon" note rather
            // than opening anything, since no Clicks feature is built yet.
            Button {
                showClicksComingSoon = true
            } label: {
                navChip("person.line.dotted.person")
            }
            .accessibilityLabel("Clicks")
            .accessibilityHint("Shared face-data circles. Coming soon.")

            NavigationLink {
                // SettingsView's developer section (MYCLICK_DEVELOPER only) needs the live RosterStore so
                // "Export roster" dumps exactly what's enrolled now — hand it the SAME shared store the
                // recognition pipeline reads (model.store). The init parameter only exists under the flag, so
                // the call site is gated to match: public release builds get the parameterless SettingsView.
                #if MYCLICK_DEVELOPER
                SettingsView(settings: settings, rosterStore: model.store)
                #else
                SettingsView(settings: settings)
                #endif
            } label: {
                navChip("gearshape")
            }
            .accessibilityLabel("Settings")
        }
        .buttonStyle(.plain)
    }

    // MARK: - floating tool pill (component-ready; no viewfinder tool yet)

    /// The named coordinate space the viewfinder's floating tool pill measures against.
    static let viewfinderPillSpace = "viewfinderPillSpace"

    /// The viewfinder's pill tools — TOGGLES ONLY today (the card has no actions on this surface). The MIC
    /// toggle moved here off the old bottom-bar button: tapping the card's Mic tile flips `settings.micEnabled`
    /// exactly as the removed button did (the `onChange` below applies it live via `model.applyMicrophone`).
    /// The status HUD strip (`CameraStatusStrip`) still shows the mic state always-on — the card is the CONTROL,
    /// the HUD is the always-on INDICATOR. Normal Mode (the only OTHER viewfinder tool on the roadmap) is a
    /// separate, not-yet-built feature, OUT OF SCOPE here — adding it later is one more `PillTool` in this array.
    private func viewfinderTools() -> [PillTool] {
        [
            PillTool.toggle(spec: .mic,
                            isOn: { settings.micEnabled },
                            activate: { settings.micEnabled.toggle() }),
        ]
    }

    /// The frame the merged toolbar floats inside — the FULL viewfinder edge to edge (AH3, Carl: "make it
    /// completely free and unhinged of any other defining context"), EXCEPT the top is inset by the device-true
    /// top safe inset. The old full-width system nav bar is gone (Layer 1, floating tool pill), so the top band
    /// is free chrome now; the only thing still up there is the system Dynamic Island. We keep the pill BELOW it
    /// so the pill can never tuck under the island and become ungrabbable (the trap this layer fixes), in both
    /// orientations. Bottom / left / right stay free — the bar may still sit over the shutter and to the screen
    /// edges (AH3). The default spawn spot still clears the island (see `PillRest.defaultRest`).
    private func pillSafeFrame(proxy: GeometryProxy) -> CGRect {
        let top = deviceSafeArea.top
        return CGRect(x: 0, y: top, width: proxy.size.width, height: max(0, proxy.size.height - top))
    }

    @ViewBuilder private var reviewPill: some View {
        let d: CGFloat = 56
        let ready = queue.readyCount
        let processing = model.processingCount
        let total = ready + processing
        // Done-fraction of the current processing batch, with `ready` and `processing` disjoint: how many
        // of the in-flight shots have finished obscuring. The ring is shown only while processing and fills
        // this fraction clockwise from the top (a clean determinate progress bar, not a chasing comet).
        let fraction = total > 0 ? Double(ready) / Double(total) : 1.0
        Button {
            // Bump the open counter FIRST so the `.id(lightTableOpenCount)` below mints a fresh Light Table
            // surface for this open (defeats the reopen-blank regression — see `lightTableOpenCount`).
            lightTableOpenCount += 1
            // Warm UP into the Light Table: a slow cross-dissolve in place over the live feed (issue #153).
            withAnimation(.easeInOut(duration: 1.0)) { model.showReview = true }
        } label: {
            ZStack {
                // Background: the obscured thumbnail, or a neutral glyph until the first capture resolves.
                // The PICTURE rolls with the phone: the thumbnail (and the placeholder glyph) counter-rotate
                // by `model.glyphRotation` — the SAME device-driven angle that keeps the flip glyph upright —
                // so the captured scene stays visually upright as the phone turns to landscape and back. The
                // rotation is applied to the IMAGE CONTENT inside the circular clip; the round frame and the
                // white rim stay fixed (the circle is orientation-symmetric, so a rolled picture still fills
                // it). Earlier this circle was deliberately orientation-INVARIANT (build-56 rule); that is
                // now reversed FOR THE PICTURE only — a photo printed sideways on the button read wrong in
                // landscape. The count badge below is TEXT and stays upright (text labels don't rotate), and
                // the progress ring is a full circle so it is orientation-agnostic either way.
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
                .rotationEffect(model.glyphRotation)
                .animation(.easeInOut(duration: 0.25), value: model.glyphRotation)
                .frame(width: d, height: d)
                .clipShape(Circle())
                // Thin white rim so the circle reads against any scene.
                Circle().stroke(.white.opacity(0.9), lineWidth: 2)
                    .frame(width: d, height: d)
                // Determinate progress bar — only while a batch is processing. A clean 360° ring that
                // starts empty at the top and fills CLOCKWISE as photos finish (`fraction` = done / batch),
                // not a chasing comet: the arc is anchored at the top (no rotation) and only its trim length
                // grows. White/neutral (no colour-coding); it animates smoothly to each new fraction and the
                // whole ring fades out once nothing is processing.
                if processing > 0 {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .frame(width: d + 6, height: d + 6)
                        .rotationEffect(.degrees(-90))            // anchor the fill start at the top
                        .animation(.easeInOut(duration: 0.25), value: fraction)
                        .transition(.opacity)
                }
                // Count badge — the SHARED on-table TOTAL (`reviewCount` = `model.onTableCount`): the
                // persistent pocket frames PLUS any still-processing captures (wave-lt-count). It jumps to the
                // full total the instant shots are fired (not the old grows-as-each-finishes count), stays put
                // while they process, and decrements only on shred / develop. The SAME number drives the Light
                // Table's `/ total`, so the two always agree. Shown only when the table actually holds something.
                if reviewCount > 0 {
                    Text("\(reviewCount)").monospacedDigit()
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
            ? "\(reviewCount) to review, \(processing) still processing"
            : "\(reviewCount) to review")
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                // CAPTURE THE DEVICE-TRUE SAFE AREA + SIZE (issue #153 items 12 + 14 + 22). This backdrop
                // `.ignoresSafeArea()`s, so a GeometryReader behind it spans the full glass and reports the REAL
                // insets AND the REAL size on device — the one place above the safe-area-respecting Light Table
                // overlay where both survive. The loupe's own nested reader lies about BOTH on device (zero
                // insets + ~45% inflated width), so we stash the truth here (`deviceSafeArea` / `deviceScreenSize`)
                // and thread it into the loupe: its chrome clears the Dynamic Island (12/14) and its film + photo
                // centre on the real width instead of overflowing (22).
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { deviceSafeArea = proxy.safeAreaInsets; deviceScreenSize = proxy.size }
                            .onChange(of: proxy.safeAreaInsets) { _, new in deviceSafeArea = new }
                            .onChange(of: proxy.size) { _, new in deviceScreenSize = new }
                    }
                    .ignoresSafeArea()
                )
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
                    // A NEUTRAL BALANCER in the trailing slot so the shutter stays centred. The mic control
                    // used to live here (the audio-mute branch put it in this slot); it now lives ONLY on the
                    // tool card (the pill's Mic toggle — see `viewfinderTools()`), so this slot is empty again.
                    // The status HUD strip (`CameraStatusStrip`) still shows the mic state always-on. Same
                    // 56x56 footprint as the flip button keeps the shutter dead-centre.
                    Color.clear.frame(width: 56, height: 56)
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 40)
            }
            // The round light box button, parked in the bottom-right CORNER of the viewfinder (Carl's
            // hotfix: thumb-reachable, distinct from the shutter). Tapping it opens the review screen.
            // Shown once there is ANYTHING to show: a last-capture thumbnail to wear (the persistent
            // camera-roll affordance — it stays put after the table empties, just like Apple's roll
            // thumbnail), OR something on the table, OR a burst still processing. The earlier
            // `reviewCount > 0 || processing > 0` gate dropped the whole pill the instant the table
            // emptied, so the last-picture thumbnail vanished and the pill reappeared blank (the neutral
            // `photo.stack` glyph) on the next shot — the regression. Keying visibility off
            // `lastThumbnail` too keeps the last shot worn on the button between bursts; the badge and
            // the progress ring are still independently guarded INSIDE `reviewPill` (badge only when the
            // table holds something, ring only while processing), so an empty-table pill shows just the
            // thumbnail — no stale count, no ring.
            .overlay(alignment: .bottomTrailing) {
                if model.lastThumbnail != nil || reviewCount > 0 || model.processingCount > 0 {
                    reviewPill
                        .padding(.trailing, 20)
                        .padding(.bottom, 40)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // The build number moved to Settings > Developer (Carl's request) so it no longer overlaps the
            // Light Table button in this corner. The shutter-latency timing diagnostic stays here, but ONLY
            // when the Developer "Shutter latency" toggle is on (default OFF) — so the default viewfinder
            // corner is clean. Text labels are NOT counter-rotated (build 56, Carl: text labels shouldn't
            // rotate); only icon glyphs (e.g. the flip-camera button) spin to stay upright.
            if settings.showShutterLatency, let ms = model.lastCaptureMs {
                Text("\(ms)ms")
                    .font(.system(size: 7, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.4), in: Capsule())
                    .padding(.trailing, 14).padding(.bottom, 52)
            }
        }
        // The old always-on status strip is GONE (item A) — its mic indicator now lives on the merged toolbar
        // (`FloatingToolPill`), where the same glyph is BOTH the live state read AND a one-tap shortcut. One
        // bar, no separate HUD: the floating toolbar is the status display.
        #if DEBUG
        // LIVE PEAK-MEMORY HUD (wave-lazy-render — the burst-memory measurement readout). Mirrors the
        // bottom-trailing latency readout's weight (~7pt monospaced white on a faint dark capsule) but rides the
        // bottom-LEADING corner, so the two diagnostics never collide. Reads `MemoryWatchdog.shared` (the
        // `phys_footprint` high-water mark the system scores) and ticks ~twice a second via a periodic
        // `TimelineView`, so Carl can watch a rapid-fire burst's footprint live. Gated on BOTH `#if DEBUG` (the
        // watchdog is DEBUG-only) and the Settings > Developer "Peak memory HUD" toggle (default OFF), so the
        // default viewfinder corner stays clean. Non-hit-testing — it never blocks the shutter.
        .overlay(alignment: .bottomLeading) {
            if settings.showPeakMemory {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    // "current / peak" — current is the LIVE footprint, peak the high-water mark. If current
                    // keeps climbing and never falls between shots, the growth is a real per-photo leak.
                    Text("\(Int(MemoryWatchdog.shared.currentMB.rounded())) / \(Int(MemoryWatchdog.shared.peakMB.rounded())) MB")
                        .font(.system(size: 7, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.4), in: Capsule())
                }
                .padding(.leading, 14).padding(.bottom, 52)
                .allowsHitTesting(false)
            }
        }
        #endif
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
        // determinate progress ring that fills as shots finish (issue #40 follow-up), so there is no
        // separate "processing N" hint here — progress and the count live on the button, no banner
        // competing for attention.
        // The Light Table is NOT a bottom-up modal (issue #153 warm-up). It "warms up" in place over the
        // live viewfinder: a slow opacity cross-dissolve — the live feed dissolves into the review surface
        // like a light bulb coming up to temperature, and switch-off warms it back down. So it's a
        // full-screen overlay in THIS ZStack (above the viewfinder, capturing gestures), gated by
        // `showReview`, with `.transition(.opacity)`; the `showReview` toggles are wrapped in a slow
        // `withAnimation(.easeInOut(duration: 1.0))` at the call sites (reviewPill open, onPowerOff close).
        // If the encrypted pocket could not be opened (Keychain unavailable) the Light Table is
        // unavailable, so we fall back to the in-memory ReviewView rather than show nothing — the
        // documented degraded path, logged at construction, not a silent swap. The fallback crossfades too.
        .overlay {
            if model.showReview {
                Group {
                    if let lightTable = model.lightTable {
                        LightTableView(session: lightTable,
                                       liveFrame: model.displayImage,
                                       saver: PhotoLibrarySaver(),
                                       // The DEVICE-TRUE safe area + size captured at the viewfinder root (items
                                       // 12 + 14 + 22): the table's own GeometryReader reports zeros AND an
                                       // inflated width at this overlay depth on device, so the loupe must inset
                                       // by THIS safe area and lay out against THIS size, not the nested lies.
                                       deviceSafeArea: deviceSafeArea,
                                       deviceScreenSize: deviceScreenSize,
                                       // In-flight captures not yet in the pocket, so the table's `index / total`
                                       // total matches the viewfinder badge's shared on-table count (wave-lt-count).
                                       processingCount: model.processingCount,
                                       // Feed the Light Table's heads-up status strip: the mic mute state and
                                       // the glyph counter-rotation, so its HUD matches the pill (the toggle
                                       // states come from the shared LightTableSession inside the table itself).
                                       micEnabled: settings.micEnabled,
                                       // The Light Table card's Mute toggle flips the SAME setting the viewfinder
                                       // does; the onChange(of: settings.micEnabled) below applies the audio session.
                                       onMicToggle: { settings.micEnabled.toggle() },
                                       glyphRotation: model.glyphRotation,
                                       onPowerOff: { withAnimation(.easeInOut(duration: 1.0)) { model.showReview = false } })
                            // Fresh surface identity per open (see `lightTableOpenCount`): forces a brand-new
                            // `LightTableView` with `activated == false` every reopen, so `onAppear` →
                            // `playActivation()` re-warms it instead of the view coming back powered-down.
                            .id(lightTableOpenCount)
                    } else {
                        ReviewView(queue: queue, settings: settings)
                    }
                }
                // NOTE: no `.ignoresSafeArea()` here. The Light Table's own frosted backdrop fills the
                // screen via its INTERNAL ignoresSafeArea, but the surface itself must RESPECT the safe
                // area so its top-leading power switch sits below the Dynamic Island / status bar rather
                // than tucking behind it (a real-device bug the simulator's lenient status bar hid).
                .transition(.opacity)
            }
        }
        // THE FLOATING NAV CHIPS — People / Clicks / Settings (Layer 1, floating tool pill). Fixed (non-draggable)
        // chips that replace the old system nav bar, which ate the draggable pill's touches at the top. Top-trailing
        // in the safe area (below the Dynamic Island), where the old cluster sat. Hidden during the Light Table
        // review, exactly as the old nav bar was (the same `showReview` toggle). CRITICAL z-order: this overlay
        // comes IMMEDIATELY BEFORE the pill overlay in the chain, so it renders BELOW the pill — the draggable pill
        // stays on top and can never be trapped under the chips.
        .overlay(alignment: .topTrailing) {
            if !model.showReview {
                navChips
                    .padding(.trailing, 12)
                    .padding(.top, 8)
            }
        }
        // THE FLOATING TOOL PILL on the viewfinder — a TAP opens the TOOL CARD (now with the Mic toggle on it;
        // see `viewfinderTools()`). The card is toggles-only on this surface (no actions yet). The pill is only
        // mounted while the Light Table is NOT covering the viewfinder (the table vends its own pill + card), so
        // the two never stack. A DRAG still repositions the pill (its snap / persist behaviour is unchanged).
        // It is the LAST overlay in the chain, so it stays on top of the nav chips above and is always grabbable.
        .overlay {
            if !model.showReview {
                GeometryReader { proxy in
                    FloatingToolPill(
                        surface: .viewfinder,
                        tools: viewfinderTools(),
                        safeFrame: pillSafeFrame(proxy: proxy),
                        coordinateSpaceName: Self.viewfinderPillSpace,
                        restFor: { settings.pillRest(for: $0, orientation: $1) },
                        onRestChanged: { settings.setPillRest($2, for: $0, orientation: $1) },
                        // The card's Mic tile glyph (and the pill chevron) counter-rotate by this so they stay
                        // upright in landscape, matching the flip / shutter glyphs and the status HUD.
                        glyphRotation: model.glyphRotation
                    )
                    // The named space rides the pill (which fills the full-screen GeometryReader), so the bar's
                    // position and its drag share ONE physical-screen-aligned origin — no jump on drag-start.
                    .coordinateSpace(name: Self.viewfinderPillSpace)
                }
                // The pill's GeometryReader covers the FULL physical screen (AH3): proxy.size is the whole
                // screen and its origin is the physical top, so the bar can be dragged edge to edge.
                .ignoresSafeArea()
            }
        }
        .onAppear {
            model.start()
            // Apply the persisted mic state so the polite (muted) audio session is in force from the
            // first frame — this is what keeps other audio playing when the camera opens.
            model.applyMicrophone(enabled: settings.micEnabled)
            // Seed the live-detection burst-suspend lever into the model from the persisted setting
            // (wave-suspend-detect). `start()` already re-sources it from UserDefaults, but pushing the
            // live `@Published` value here keeps the model in step if the toggle was flipped while the
            // camera was closed, and the `onChange` below applies any flip while the camera is live.
            model.setPauseDetectionDuringBurst(settings.pauseDetectionDuringBurst)
            #if DEBUG
            // DEVICE-TRUTH DUMP (issue #153 items 22 / 12 / 25). Under `-LoupeDiagnostic`, auto-enter the Light
            // Table review on launch (the same open path the review pill takes), so the loupe can then auto-open
            // on the first real pocket frame and write the geometry dump with no manual taps. Launch-arg gated
            // (MUST run on device); a short delay lets the pocket store finish reconciling first. No-op normally.
            if LoupeDiagnostic.enabled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    lightTableOpenCount += 1
                    model.showReview = true
                }
            }
            #endif
        }
        .onDisappear { model.stop() }
        // Apply a live flip of the mic toggle to the running camera's audio session immediately, so
        // turning the mic on/off takes effect without re-opening the camera (the onAppear above applies
        // the persisted state on open; this covers a flip while the camera is live).
        .onChange(of: settings.micEnabled) { _, enabled in
            model.applyMicrophone(enabled: enabled)
        }
        // Apply a live flip of the burst-suspend lever to the running camera (wave-suspend-detect), so an
        // A/B flip in Settings > Developer takes effect immediately without re-opening the camera.
        .onChange(of: settings.pauseDetectionDuringBurst) { _, newValue in
            model.setPauseDetectionDuringBurst(newValue)
        }
        .onChange(of: model.lastError) { _, newValue in showError = (newValue != nil) }
        .alert("Capture failed", isPresented: $showError) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
        // Placeholder "coming soon" note for the Clicks chip (issue #71). Plain, honest copy in the founder
        // voice; no feature behind it yet. Moved here off the old system nav bar in Layer 1 (floating tool pill).
        .alert("Clicks", isPresented: $showClicksComingSoon) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Clicks — shared circles of people who recognise each other's children — are coming soon.")
        }
    }
}
