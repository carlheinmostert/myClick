import SwiftUI
import UIKit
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

/// THE LIVE PREVIEW — the obscured camera frame plus the trust-display overlay over the recognised faces.
///
/// A SEPARATE view that owns the observation of `LivePreviewStore`, exactly like `ShellRenderReadout` owns
/// the probe's and `FrostedBackdropFromStore` owns `LiveFrameStore`'s. That is the whole point of the split
/// (AF99c): this data changes once per delivered camera frame (18 fps cap), so whoever observes it repaints
/// at 18 fps. Confining that to this small view means the per-frame repaint no longer reaches
/// `ViewfinderView`'s body — and, crucially, never reaches `RingNavShell`, which wraps the camera plus BOTH
/// overlay surfaces and was measured re-rendering once per frame during a bean-handle drag.
///
/// The rendering itself is unchanged from when these lines lived inline in `ViewfinderView.body`: same
/// `scaledToFit` framing, same full-bleed, same fail-closed spinner while there is no processed frame.
private struct LivePreviewLayer: View {
    @ObservedObject var store: LivePreviewStore

    var body: some View {
        if let img = store.displayImage {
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
                        faces: store.recognisedFaces,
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
    }
}

/// The dev-gated `cam` diagnostic line. Its own view for the same reason as `LivePreviewLayer`:
/// `debugCamera` is rewritten on EVERY delivered frame, so observing it anywhere larger would repaint
/// that larger thing 18 times a second — which is precisely the bug AF99c measured.
private struct CameraStateReadout: View {
    @ObservedObject var store: LivePreviewStore

    var body: some View {
        Text("cam \(store.debugCamera.isEmpty ? "--" : store.debugCamera)")
            .font(.system(size: 11, weight: .regular, design: .monospaced))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.black.opacity(0.4), in: Capsule())
            .padding(.leading, 14).padding(.top, 8)
            .allowsHitTesting(false)
    }
}

struct ViewfinderView: View {
    @ObservedObject var model: ViewfinderModel
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings
    /// The signed-in auth session, injected at the app root over the whole nav stack (same instance the
    /// nav-chip-pushed SignInView + RosterListView bind to). The Slice-4 soft-gate card's "Try again" CTA
    /// re-runs `refreshAndProvision()` through it; reading it here also lets the People-route push the
    /// roster screen wired exactly like the People chip.
    @EnvironmentObject private var session: AuthSessionModel
    /// The single roster publisher (Phase 1 RosterAuthority), injected at the app root over the whole nav
    /// stack (the same instance `MyClickApp` constructs). Read here ONLY so the My Clicks hub `.sheet`
    /// below can re-inject it on its content: a SwiftUI sheet drops the presenter's environment objects on
    /// some iOS minors (the reason session/settings/liveFrameStore are re-injected there too), and the hub's
    /// pushed `ClickDetailView` binds `@EnvironmentObject RosterAuthority` — so without this re-injection the
    /// detail screen would crash ("No ObservableObject of type RosterAuthority found"). The viewfinder itself
    /// reads recognition from `model.store`, not this — so the camera path is unaffected.
    @EnvironmentObject private var roster: RosterAuthority
    /// The app-level online/offline state machine (Feature K14 — Offline Mode). Read here so the My
    /// Clicks button shows the offline indicator + offers tap-to-reconnect, and the offline banner can
    /// present over the camera. Injected at the app root. See docs/engineering/offline-mode-design.md.
    @EnvironmentObject private var connectivity: ConnectivityModel
    /// App lifecycle, watched so the recognition roster re-decrypts on FOREGROUND (Slice 3 refresh
    /// trigger): a backgrounded app may have signed in, switched Click, or had its session refreshed
    /// elsewhere, so coming back to the foreground re-fetches the backend roster fail-closed.
    @Environment(\.scenePhase) private var scenePhase
    /// Programmatic destination for the Slice-4 soft-gate CARD's CTA (sign-in / People). The nav chips
    /// keep their own `NavigationLink`s; this drives a SEPARATE `.navigationDestination(item:)` so the
    /// card can push a screen without touching the chip links. `.retry` doesn't navigate (it re-provisions
    /// in place), so it is NOT a route case.
    @State private var nudgeRoute: NudgeRoute?
    /// True while the card's "Try again" re-provision + re-fetch is in flight, so a double-tap can't fire
    /// two provisioning round-trips.
    @State private var retryingProvision = false
    @State private var showError = false
    /// Mirrors `model.cameraAccessDenied` into a presentation flag for the distinct permission-denied
    /// alert (#299), which offers an Open-Settings button the generic capture-failure alert lacks.
    @State private var showCameraAccessDenied = false
    /// Whether the My Clicks hub sheet is presented (item 19). The "My Clicks" button is a single tap that
    /// flips this; the hub is a full sheet (titled "My Clicks", + Add a Click in the title bar) that REPLACES
    /// the old anchored dropdown, the standalone manage screen, and the separate Family button. Closed on
    /// launch and whenever the Light Table comes up.
    @State private var showHub = false

    /// K36: whether Settings is pushed. The Settings gear moved off the old top-menu nav cluster onto the
    /// floating toolbar (`systemControls`), which is an overlay and not a `NavigationLink` context — so its tap
    /// flips this flag and a `.navigationDestination(isPresented:)` pushes the SAME `SettingsView` the old chip did.
    @State private var showSettings = false

    /// Offline Mode (K14): whether the offline options dialog (Try to reconnect / Open My Clicks) is up.
    /// A tap on the My Clicks button while offline presents this instead of opening the hub directly.
    @State private var showOfflineOptions = false

    /// Offline Mode (K14): whether the one-shot "Offline mode engaged" banner is showing. Set true on
    /// the transition INTO offline mode so the user is told once, plainly, with the limits warning.
    @State private var showOfflineBanner = false

    /// The server-blind owed-approval counts (drill-down notifications design §5). Drives the SUMMED badge
    /// on the "My Clicks" button (the grand total across admin Clicks) and is handed to the hub so its
    /// per-row badges read the SAME source. Loaded on appear + foreground (§8); the hub also reloads it.
    @StateObject private var actionableCounts = ActionableCountsModel()
    // Placeholder affordance for the future "Clicks" feature (issue #71). The icon ships now to signal the
    // shared-face-data direction; tapping it just shows a "coming soon" note. No Clicks feature is built yet —
    // that is a separate, larger track. Moved here off the old system nav bar in Layer 1 (floating tool pill).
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

    #if MYCLICK_DEVELOPER
    /// The label of the orientation PROBE currently pinned by the on-viewfinder "Cycle preview orientation"
    /// control (item 5). Mirrors the same probe Settings exposes; both drive `camera.cyclePreviewOrientationOverride()`,
    /// so cycling from either surface advances the SAME override. Dev builds only.
    @State private var orientationProbeLabel = "off (device orientation)"
    #endif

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

    /// Which physical screen edge is the device's PHYSICAL-BOTTOM (home-indicator) edge right now — the edge
    /// the shutter is glued to (Carl, iPhone convention: the shutter ALWAYS rides the physical-bottom edge and
    /// never reflows to follow the screen's new bottom in landscape). Model B orientation refactor: the UI
    /// auto-rotates, so glyphs need no counter-rotation; this is one of only two manual exceptions, fed by the
    /// single interface-orientation signal `model.physicalOrientation`. portrait keeps the screen bottom;
    /// `landscapeRight` (interface) puts the home edge on the screen RIGHT; `landscapeLeft` (interface) on the
    /// screen LEFT. The signal holds its last-good value when flat/unknown, so this never flip-flops.
    /// DEVICE-VERIFIABLE: the EDGE SIDE (which landscape maps to leading vs trailing) is confirmable only on a
    /// real device; if the cluster lands on the wrong landscape edge, swap the two landscape cases below.
    private enum PhysicalBottomEdge { case bottom, leading, trailing }

    private var physicalBottomEdge: PhysicalBottomEdge {
        switch model.physicalOrientation {
        case .landscapeRight: return .trailing   // interface landscapeRight -> home edge on the RIGHT (was glyphRotation +90)
        case .landscapeLeft:  return .leading     // interface landscapeLeft  -> home edge on the LEFT  (was glyphRotation -90)
        case .portrait:       return .bottom      // portrait (and any flat/unknown fallback) -> screen bottom, unchanged
        }
    }

    /// The bottom control CLUSTER — flip, shutter, and a neutral balancer in one line — laid out so the shutter
    /// stays centred on the physical-bottom edge. The SAME three controls in the SAME order in every
    /// orientation; only the AXIS changes (horizontal when the home edge is the screen bottom, vertical when it
    /// has ridden to a side). Pulled out of `body` so the three edge anchorings (portrait bottom / landscape
    /// leading / landscape trailing) share one definition and the shutter can never drift off-centre.
    ///
    /// In a VERTICAL (landscape) cluster the first element sits at the TOP of the column. To keep "flip on one
    /// physical side of the shutter, balancer on the other" reading in the same rotational sense as portrait, the
    /// column order is reversed for the trailing edge so the flip glyph lands on the matching physical side of
    /// the shutter. The glyphs read upright because the UI auto-rotates (Model B refactor — no manual glyph
    /// counter-rotation), regardless of the cluster axis. A NEUTRAL 56x56 balancer fills the slot opposite
    /// `flipButton` so the shutter stays dead-centre on its edge (the mic control now lives on the tool card).
    @ViewBuilder private func bottomControlCluster(vertical: Bool, reversed: Bool) -> some View {
        if vertical {
            VStack {
                if reversed {
                    Color.clear.frame(width: 56, height: 56)
                    Spacer()
                    shutterButton
                    Spacer()
                    flipButton
                } else {
                    flipButton
                    Spacer()
                    shutterButton
                    Spacer()
                    Color.clear.frame(width: 56, height: 56)
                }
            }
        } else {
            HStack {
                flipButton
                Spacer()
                shutterButton
                Spacer()
                Color.clear.frame(width: 56, height: 56)
            }
        }
    }

    /// A subtle LANDSCAPE-ONLY scrim behind the bottom control cluster (Model B refactor). In landscape the
    /// preview is now full-bleed, so the flip / shutter / balancer would otherwise float over the live feed
    /// with no contrast. This draws a gentle gradient hugging the device home-indicator edge — darkest at the
    /// edge, fading to clear toward the centre — so the controls stay legible (the iPhone-camera convention),
    /// without the heavy bar the portrait layout never needed. Non-hit-testing, so it never steals a tap.
    /// PORTRAIT never calls this (its `.bottom` case draws no scrim), so portrait layout is byte-identical.
    @ViewBuilder private func landscapeControlScrim(edge: PhysicalBottomEdge) -> some View {
        // The gradient runs across the screen toward the home-indicator edge. ~150pt of fade is enough to seat
        // the ~56pt cluster column with a comfortable margin; opacity is kept low so it reads as a hint, not a bar.
        let dark = Color.black.opacity(0.32)
        let clear = Color.black.opacity(0)
        LinearGradient(
            gradient: Gradient(colors: edge == .trailing ? [clear, dark] : [dark, clear]),
            startPoint: .leading, endPoint: .trailing
        )
        .frame(width: 150)
        .frame(maxWidth: .infinity, maxHeight: .infinity,
               alignment: edge == .trailing ? .trailing : .leading)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// The shutter button — identical internals in both layouts. Factored out so the portrait bottom
    /// bar and the landscape trailing bar share it. Drawn via `ShutterModeIcon` so it mirrors the pill's
    /// mode miniatures (#666 / D14 — the two always-on signals stay one visual family).
    @ViewBuilder private var shutterButton: some View {
        let showStopChrome = model.isRecordingVideo
            && CaptureModeRouting.showsRecordingStopAffordance(modeRawValue: model.captureMode.rawValue)
        Button {
            model.shutterPressed()
        } label: {
            ShutterModeIcon(mode: model.captureMode,
                            size: 72,
                            isRecording: showStopChrome)
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        // Stable id so the shutter-feedback rig (item 55) can real-tap the actual button rapidly and assert
        // the synchronous-feedback contract from the event log. Inert in production (no behaviour attached).
        .accessibilityIdentifier("viewfinder.shutter")
        .accessibilityLabel(model.captureMode.accessibilityName)
        .accessibilityHint({
            switch model.captureMode {
            case .live:
                return "Captures a Live Photo"
            case .video:
                return showStopChrome ? "Stops recording" : "Starts recording"
            case .photo:
                return "Takes a photo"
            }
        }())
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
                // Model B refactor: the UI auto-rotates, so the glyph stays upright without any manual
                // counter-rotation. No `.rotationEffect` here.
                .frame(width: 56, height: 56)
        }
        .disabled(model.isSwitching)
    }

    // The viewfinder's Light Table entry COUNT lived here (`reviewCount` -> the drill-IN handle's badge). Both
    // were REMOVED in #12 — the Light Table entry + its count now live solely on RingNavShell's right-edge
    // PeanutHandle, fed by the SAME `model.onTableCount`. Nothing on the viewfinder bar reads the count any more.
    // Model B note: there is no longer any thumbnail/count glyph here to counter-rotate — the UI auto-rotates.

    // MARK: - soft-gate nudge card (Slice 4)

    /// Where the soft-gate card's CTA pushes. Hashable so it can key a `.navigationDestination(item:)`,
    /// separate from the nav chips' own links. `.retry` is NOT here — it re-provisions in place rather
    /// than navigating, so it never becomes a route.
    private enum NudgeRoute: Hashable {
        /// The sign-in screen (the `.signedOut` card CTA).
        case signIn
        /// The People screen — RosterListView, which owns the ResponsibilityGate + enrol entry (the
        /// `.emptyRoster` card CTA).
        case people
    }

    /// THE SOFT-GATE CARD (Slice 4, Carl's locked choice for the DURABLE outcomes). A restrained, honest
    /// card low on the screen with ONE founder-voice line and ONE clear button, shown only when the
    /// published `rosterOutcome` maps to a `.card` nudge (signed out / empty roster / no active Click).
    /// Monochrome (translucent dark + white, no colour-coding — house rule), and it slots BELOW the
    /// floating tool pill in the z-order (mounted as an overlay BEFORE the pill overlay) so it never traps
    /// the draggable pill, and well above the bottom bar so it never overlaps the shutter. Hidden during
    /// the Light Table review. Counter-rotation is unnecessary — the card is centred body text, not a
    /// glyph, and the interface re-lays it out per orientation (it reads upright in both, like the banner).
    @ViewBuilder private func softGateCard(_ nudge: ViewfinderModel.NudgeState) -> some View {
        VStack(spacing: 12) {
            Text(nudge.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let cta = nudge.cta {
                Button {
                    handleNudgeCTA(cta.action)
                } label: {
                    HStack(spacing: 6) {
                        if cta.action == .retry && retryingProvision {
                            ProgressView().tint(.black)
                        }
                        Text(cta.label).font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                // The retry button disables itself while a re-provision round-trip is in flight so a
                // double-tap can't fire two; the navigating CTAs never need it.
                .disabled(cta.action == .retry && retryingProvision)
                .accessibilityLabel(cta.label)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(maxWidth: 360)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.22), lineWidth: 1))
        .padding(.horizontal, 24)
        // Sit LOW on the screen but clear of the bottom control bar (shutter + flip live there). This
        // bottom inset keeps the card above them in BOTH orientations (the bar is gravity-bottom either
        // way), while the alignment(.bottom) of the hosting overlay anchors it down here.
        .padding(.bottom, 132)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Recognition unavailable. \(nudge.message)")
    }

    // MARK: - Clicks pill + dropdown (recognition-union spec §7.1; Clicks UX wave 2)

    /// The pure presentation behind the pill + dropdown — the count, the names list, the 0-state, and the
    /// founder-voice copy — derived from the SAME contributing-Clicks union the old report chip used
    /// (`model.contributingClicks`). One source of truth: the count on the pill and the rows in the
    /// dropdown can never disagree with what the camera is actually recognising.
    private var clicksPresentation: ContributingClicksPresentation {
        ContributingClicksPresentation(model.contributingClicks)
    }

    /// THE MY CLICKS BUTTON — the collapsed control in the floating nav cluster (item 19). It REPLACES the
    /// old contributing-Clicks dropdown pill AND the separate Family nav chip: a Clicks glyph + the live
    /// contributing COUNT, a single tap PRESENTS THE HUB sheet (`showHub`). A summed owed-approvals BADGE
    /// (the grand total across admin Clicks, §6.1) rides the top-trailing corner when there is owed work —
    /// this is #362's social drill-down at the top level (button sum → per-Click → admit/approve). Same
    /// translucency / stroke as `navChip`; monochrome (no hue — design law), flat. The glyph reads upright
    /// because the UI auto-rotates (Model B refactor — no manual glyph counter-rotation).
    /// Offline Mode (K14): the streaming-publish destinations the Light Table may offer. When OFFLINE we
    /// pass an EMPTY set, so no per-Click stream bands are armable — streaming-publish (which needs the
    /// server) is blocked. Develop-to-My-Photos is unaffected: the My Photos band is a purely on-device
    /// Apple Photos save, so the core promise ("always be able to take photos on last-known Click data")
    /// holds. Online, this is exactly the live `model.streamingClickIDs`. See design §7–§8.
    private var offlineGatedStreamingClickIDs: [UUID] {
        connectivity.isOffline ? [] : model.streamingClickIDs
    }

    /// K36: the My Clicks pill (`clicksPill`) and its owed-approvals badge (`myClicksOwedBadge`) moved onto the
    /// floating toolbar's `systemControls` (the `MyClickBarButton`), which now owns the count, the K14 offline
    /// `wifi.slash` + reconnect, the owed badge, and opening the hub. `viewfinderSystemControls` builds that
    /// value from the same `clicksPresentation` + `actionableCounts` sources these used to read.

    /// VoiceOver label for the My Clicks button — folds the contributing count AND any owed total into one
    /// spoken phrase so it reads the same facts the glyph + badge show.
    private func myClicksAccessibilityLabel(_ p: ContributingClicksPresentation) -> String {
        var phrase = "My Clicks. \(p.pillAccessibilityLabel)"
        if connectivity.isOffline {
            phrase += " Offline mode — running on last-known Clicks. Tap to try to reconnect."
        }
        let owed = actionableCounts.grandTotal
        if owed > 0 {
            phrase += actionableCounts.isStale
                ? " \(owed) waiting on you, last known."
                : " \(owed) waiting on you."
        }
        return phrase
    }

    /// Run the soft-gate card's CTA. `.signIn` / `.enrol` push the corresponding screen on the existing
    /// nav stack (a successful sign-in / enrol re-fires `refreshRoster()` through the app's existing
    /// triggers, clearing the card); `.retry` re-runs provisioning in place then re-fetches the roster.
    private func handleNudgeCTA(_ action: ViewfinderModel.NudgeState.Action) {
        switch action {
        case .signIn:
            nudgeRoute = .signIn
        case .enrol:
            nudgeRoute = .people
        case .retry:
            guard !retryingProvision else { return }
            retryingProvision = true
            Task {
                // Best-effort, fail-loud-but-not-crashy: refreshAndProvision publishes its own
                // in-flight/failure state to `session.provisioning` (and SignInView renders it); any
                // throw is logged, never crashes. Either way we re-fetch the roster afterward, so the
                // card updates to the new outcome (clears on success, stays on a still-degraded state).
                do { try await session.refreshAndProvision() }
                catch { AuthDiagnostics.log.error("soft-gate retry provisioning failed: \(error.localizedDescription, privacy: .private)") }
                await model.refreshRoster()
                await MainActor.run { retryingProvision = false }
            }
        }
    }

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

    /// The local-roster change-stamp handed to `RosterListView` so it re-reads promptly when the DEBUG
    /// multi-account switcher swaps the active account's roster file (BUG 2). In a production build the
    /// roster is never re-pointed, so this is a constant 0 and the list reloads only on `.onAppear` —
    /// the path stays byte-identical.
    private var localRosterGenerationValue: Int {
        #if MYCLICK_DEVELOPER
        model.localRosterGeneration
        #else
        0
        #endif
    }

    // K36: the floating nav cluster (`navChip` + `navChips` — the My Clicks pill + the Settings gear) was
    // removed. Those controls moved onto the floating toolbar's leading `systemControls` (see
    // `viewfinderSystemControls` below and the `MyClickBarButton` / `SettingsBarButton` in FloatingToolPill),
    // so they are reachable on every surface the pill spans rather than only the viewfinder's top band.

    /// K36: the leading SYSTEM CONTROLS (myClick + Settings) handed to the viewfinder's `FloatingToolPill` so
    /// they ride the toolbar and are reachable regardless of surface. This folds the OLD top-menu nav cluster
    /// (`navChips` — the My Clicks pill + the Settings gear) into the pill. It preserves every behaviour: the
    /// contributing COUNT, opening the Clicks hub, the K14 offline `wifi.slash` + tap-to-reconnect (a tap while
    /// offline flips `showOfflineOptions`, exactly as the old pill did), the summed owed-approvals badge, and
    /// opening Settings (via `showSettings`, since the pill is an overlay, not a NavigationLink context).
    private var viewfinderSystemControls: PillSystemControls {
        let p = clicksPresentation
        return PillSystemControls(
            clicksCount: p.count,
            clicksIsEmpty: p.isEmpty,
            isOffline: connectivity.isOffline,
            owedCount: actionableCounts.grandTotal,
            owedIsStale: actionableCounts.isStale,
            myClickAccessibilityLabel: myClicksAccessibilityLabel(p),
            onMyClick: {
                // K14: offline -> offer reconnect first (Carl: "tapping it re-engages online mode"); else open hub.
                if connectivity.isOffline {
                    showOfflineOptions = true
                } else {
                    showHub = true
                }
            },
            onSettings: { showSettings = true })
    }

    // MARK: - floating tool pill (component-ready; no viewfinder tool yet)

    /// The named coordinate space the viewfinder's floating tool pill measures against.
    static let viewfinderPillSpace = "viewfinderPillSpace"

    /// X39 — the cover token for "a card screen was PUSHED over the camera" (Settings, People, Clicks,
    /// premises, and anything added later). Acquired in this view's `onDisappear` and released in its
    /// `onAppear`, which between them are the app's general push signal — no per-destination wiring.
    /// Sheets do not unmount the presenter, so they declare their own covers via `coversCameraPreview`.
    static let navigationCoverToken = "camera.navigation"

    /// The viewfinder's pill tools — TOGGLES ONLY today (the card has no actions on this surface). The MIC
    /// toggle moved here off the old bottom-bar button: tapping the card's Mic tile flips `settings.micEnabled`
    /// exactly as the removed button did (the `onChange` below applies it live via `model.applyMicrophone`).
    /// The status HUD strip (`CameraStatusStrip`) still shows the mic state always-on — the card is the CONTROL,
    /// the HUD is the always-on INDICATOR. Normal Mode (the only OTHER viewfinder tool on the roadmap) is a
    /// separate, not-yet-built feature, OUT OF SCOPE here — adding it later is one more `PillTool` in this array.
    private func viewfinderTools() -> [PillTool] {
        [
            // The mic is CARD-ONLY (`showsBarChip: false`): it appears inside the tool card unchanged — tapping
            // the card's Mic tile flips `settings.micEnabled` exactly as before — but never as a bar chip. (The
            // bar's leading slot used to host the drill-IN handle; that was removed in #12, so the viewfinder bar
            // now carries no leading content at all.)
            PillTool.toggle(spec: .mic,
                            showsBarChip: false,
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

    /// X38 — adopt a GeometryReader glass measurement only when DeviceGlassPolicy trusts it; a collapsed
    /// (~265pt) or inflated (~655pt) reading against a co-mounted ring overlay is refused so it cannot feed
    /// the deviceScreenSize <-> overlay.frame loop.
    private func adoptDeviceGlass(size: CGSize, safeArea: EdgeInsets?) {
        let known = CGSize(width: max(deviceScreenSize.width, model.deviceScreenSize.width),
                           height: max(deviceScreenSize.height, model.deviceScreenSize.height))
        guard let adopted = DeviceGlassPolicy.adopt(candidate: size,
                                                    known: known,
                                                    screen: UIScreen.main.bounds.size) else { return }
        if let safeArea {
            deviceSafeArea = safeArea
            model.deviceSafeArea = safeArea
        }
        let sizeChanged = abs(adopted.width - deviceScreenSize.width) > 0.5
            || abs(adopted.height - deviceScreenSize.height) > 0.5
        deviceScreenSize = adopted
        model.deviceScreenSize = adopted
        if sizeChanged {
            // proxy.size changes on real rotation — keep the shutter anchor honest.
            model.refreshPhysicalOrientation()
        }
    }

    // THE DRILL-IN HANDLE STATE + its `openLightTable()` warm-up open were REMOVED in #12. The viewfinder's
    // Light Table entry no longer lives on the floating tool bar — it lives solely on RingNavShell's right-edge
    // PeanutHandle (always visible, #329), which crosses to the `.lightTable` surface. The in-place
    // `model.showReview` open path remains for the `-LoupeDiagnostic` device dump (see `onAppear` below), which
    // bumps `lightTableOpenCount` + sets `showReview` inline.

    var body: some View {
        // Map the roster outcome to its nudge ONCE per body pass, so the transient banner (.banner) and the
        // soft-gate card (.card) overlays below provably branch on the SAME value and the mapper runs once.
        // `.animation(value:)` stays keyed on the raw `model.rosterOutcome`.
        let nudge = ViewfinderModel.nudge(for: model.rosterOutcome)
        return ZStack {
            // SOLID BLACK LETTERBOX BARS. The #216 "translucent viewfinder" frosted backdrop
            // (FrostedViewfinderBackdrop, treatment .viewfinder) was REVERTED here: on iPhone 17 Pro /
            // iOS 26.5.1 it `.scaledToFill()`-overflowed the back layer and INFLATED the device-size capture
            // below (~45%, the documented Light-Table loupe width-inflation), shifting the whole viewfinder
            // coordinate system — the preview lost its 4:3 letterbox, the camera-select button fell off the
            // left edge, and the right-edge chrome ran off the right. Restoring the plain black back layer
            // keeps the device-size capture honest. Re-doing #216's frosted bars WITHOUT inflating the layout
            // (constrain + clip the backdrop) is a separate follow-up.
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
                            .onAppear {
                                adoptDeviceGlass(size: proxy.size, safeArea: proxy.safeAreaInsets)
                            }
                            .onChange(of: proxy.safeAreaInsets) { _, new in
                                // Safe-area alone does not drive the ring frame loop — adopt freely.
                                deviceSafeArea = new; model.deviceSafeArea = new
                            }
                            .onChange(of: proxy.size) { _, new in
                                // X38 — refuse collapsed/inflated measurements. Co-mounting a heavy ring
                                // overlay (LT/Stream `.ignoresSafeArea`) collapses ViewfinderView to ~265pt;
                                // writing that into `model.deviceScreenSize` re-frames the overlay and
                                // re-collapses forever (MainActor event-loop hang on bean→LT).
                                adoptDeviceGlass(size: new, safeArea: nil)
                            }
                    }
                    .ignoresSafeArea()
                )
            // AF99c — the live frame + trust-display overlay moved into `LivePreviewLayer`, which owns the
            // observation of `model.livePreview`. This body must NOT observe that store: it repaints once
            // per delivered camera frame, and containing that repaint to the one small view that draws it
            // is the whole fix. Rendering is unchanged.
            LivePreviewLayer(store: model.livePreview)
            // THE SHUTTER IS GLUED TO THE DEVICE'S PHYSICAL-BOTTOM EDGE (Carl, iPhone convention). In portrait
            // that is the screen bottom; in landscape it RIDES to the side that was the portrait-bottom — the
            // screen RIGHT when the phone is tilted left, the screen LEFT in the other landscape — and it does
            // NOT reflow to follow the screen's new bottom. The earlier build-53 rule pinned the cluster to the
            // gravity-bottom in BOTH orientations, which in landscape sat it along the long bottom edge instead
            // of the physical-bottom side; that is what this re-anchor corrects. The cluster (flip + shutter +
            // balancer) is identical in every orientation — only the EDGE it hugs and the cluster AXIS change.
            // The mic control lives ONLY on the tool card now (the pill's Mic toggle, see `viewfinderTools()`),
            // so the trailing slot is a neutral 56x56 balancer that keeps the shutter dead-centre on its edge.
            // The whole-frame preview (build 52) is unchanged. Model B refactor: the UI auto-rotates, so the
            // glyphs read upright on their own regardless of the cluster axis; the shutter is a circle, so only
            // its POSITION moves, never a glyph. In landscape the preview is now FULL-BLEED, so a subtle scrim
            // (`landscapeControlScrim`) sits BEHIND the cluster on the home-indicator edge for legibility
            // (iPhone-style). Portrait draws NO scrim — its layout is byte-identical to before.
            switch physicalBottomEdge {
            case .bottom:
                // PORTRAIT — UNCHANGED from build 53: gravity-bottom horizontal cluster. No scrim.
                VStack {
                    Spacer()
                    bottomControlCluster(vertical: false, reversed: false)
                        .padding(.horizontal, 28)
                        .padding(.bottom, 40)
                }
            case .trailing:
                // LANDSCAPE (phone tilted left) — home edge on the screen RIGHT: a vertical cluster hugging the
                // trailing edge. Reversed so the flip glyph lands on the same physical side of the shutter as in
                // portrait. Same trailing/bottom insets as portrait, just rotated onto the trailing edge. A scrim
                // on the trailing edge (behind the cluster) keeps the controls legible over the full-bleed feed.
                ZStack(alignment: .trailing) {
                    landscapeControlScrim(edge: .trailing)
                    HStack {
                        Spacer()
                        bottomControlCluster(vertical: true, reversed: true)
                            .padding(.vertical, 28)
                            .padding(.trailing, 40)
                    }
                }
            case .leading:
                // LANDSCAPE (other landscape) — home edge on the screen LEFT: a vertical cluster hugging the
                // leading edge. Not reversed, mirroring the trailing case. Scrim on the leading edge.
                ZStack(alignment: .leading) {
                    landscapeControlScrim(edge: .leading)
                    HStack {
                        bottomControlCluster(vertical: true, reversed: false)
                            .padding(.vertical, 28)
                            .padding(.leading, 40)
                        Spacer()
                    }
                }
            }
            // THE STANDALONE BOTTOM-RIGHT REVIEW PILL IS GONE. The Light Table entry point now lives on
            // RingNavShell's right-edge PeanutHandle (always visible, #329) — NOT on the floating tool bar. The
            // earlier "drill-IN handle on the bar" was itself removed in #12, so there is exactly ONE entry point
            // and it lives on the ring's edge. The corner overlay (and its `reviewPill` builder) are removed.
        }
        // Video-only recording HUD: the distribution-cap COUNTDOWN + resolution badge (spec: "Recording HUD").
        // Live auto-stops and intentionally keeps still-like chrome, so it never shows this.
        .overlay(alignment: .top) {
            if !model.showReview,
               model.isRecordingVideo,
               CaptureModeRouting.showsRecordingElapsedTimer(modeRawValue: model.captureMode.rawValue),
               let started = model.recordingStartedAt {
                RecordingCapCountdownHUD(startedAt: started)
                    .padding(.top, max(deviceSafeArea.top, 12) + 8)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("viewfinder.recording.timer")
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
        // watchdog is DEBUG-only) and the Settings > Developer "Memory watchdog" master switch (default OFF) —
        // the SAME switch that decides whether the watchdog samples at all, so the HUD never shows a reading the
        // sampler has stopped producing. Non-hit-testing — it never blocks the shutter.
        .overlay(alignment: .bottomLeading) {
            if settings.memoryWatchdog {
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
                // AF99c — `debugCamera` is rewritten every delivered frame, so its observation is confined
                // to `CameraStateReadout` rather than sitting on this body.
                CameraStateReadout(store: model.livePreview)
            }
        }
        // ORIENTATION DIAGNOSIS HARNESS (item 5). The Settings toggle alone did nothing on the viewfinder — the
        // body never mounted any UI for it (the only consumer was the `onAppear` call that toggles the camera's
        // os_log). This overlay is the on-screen surface: it is gated on the `@ObservedObject settings`
        // `showOrientationDiagnostics` flag, so flipping the toggle in Settings and returning to the viewfinder
        // mounts/unmounts it LIVE (reactive, no relaunch). It shows the live readout the camera streams into
        // `model.orientationDiagnostic` (angle · device · position · applied orientation · probe override),
        // refreshed ~4x/sec on a pairing change, AND a "Cycle preview orientation" control that pins the LIVE
        // preview through the four candidate orientations — the same probe Settings exposes, on the camera screen
        // where the result is visible. Hit-testing is ENABLED (unlike the read-only cam line) so the button works;
        // it rides below the cam line so the two never collide. Text is not counter-rotated (project rule).
        .overlay(alignment: .topLeading) {
            if settings.showOrientationDiagnostics {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.orientationDiagnostic.isEmpty ? "orient: waiting for frame…" : model.orientationDiagnostic)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.4), in: Capsule())
                    Button {
                        orientationProbeLabel = model.camera.cyclePreviewOrientationOverride()
                    } label: {
                        Text("Cycle preview → \(orientationProbeLabel)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                }
                .padding(.leading, 14).padding(.top, 36)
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
                                       // Plain snapshot read (this body does not observe `livePreview`):
                                       // the table wants the last obscured frame as a stable backdrop, not
                                       // a per-frame republish storm into its layout.
                                       liveFrame: model.livePreview.displayImage,
                                       saver: PhotoLibrarySaver(),
                                       // §13 Publish context — NOW LIVE (INV-3). The Light Table publishes
                                       // through the real `SupabaseStreamRelayApiClient` (the same staging relay
                                       // + device-side crypto the StreamingUIRig builds), so a downward flick
                                       // actually seals the reviewed obscured copy, uploads its ciphertext (with
                                       // REAL byte progress, INV-4), and lands `publish_stream_blob`. The on-device
                                       // Click-name resolver is the SAME `contributingClicks` source the viewfinder
                                       // chip + provenance report use (the relay never sees a name). The cleared
                                       // subject set = the recognised-and-kept faces on the open table (the
                                       // photographer's review already obscured anyone hidden; the shared copy then
                                       // equals the reviewed copy) — the held interim until per-subject
                                       // distribution consent lands. The My Photos band stays the real
                                       // leak-boundary save. `-StreamingPublishMock` swaps in the in-memory mock
                                       // for feel-only testing on the camera-less simulator.
                                       publishContext: PublishContext.live(
                                           contributingClicks: model.contributingClicks.map {
                                               (clickID: $0.clickID, name: $0.name)
                                           },
                                           streamingClickIDs: offlineGatedStreamingClickIDs,
                                           liveClickName: { id in
                                               ClickNameCache.shared.displayName(forClick: id)
                                               ?? model.contributingClicks.first(where: { $0.clickID == id })?.name
                                               ?? model.streamingClickRefs.first(where: { $0.clickID == id })?.name
                                           },
                                           // #480 LIVE family filter (corrected, build 892): hide ONLY the
                                           // family Click from publish destinations — the SAME signal the
                                           // Clicks list uses to hide My Family. A peer/school Click ALWAYS
                                           // shows, even single-member (My Photos still stands). Read the
                                           // camera model's live `familyClickIDs` by id at render time.
                                           liveFamilyClick: { id in
                                               model.familyClickIDs.contains(id)
                                           },
                                           pocket: model.pocketStore),
                                       streamingClickIDs: offlineGatedStreamingClickIDs,
                                       // The DEVICE-TRUE safe area + size captured at the viewfinder root (items
                                       // 12 + 14 + 22): the table's own GeometryReader reports zeros AND an
                                       // inflated width at this overlay depth on device, so the loupe must inset
                                       // by THIS safe area and lay out against THIS size, not the nested lies.
                                       deviceSafeArea: deviceSafeArea,
                                       deviceScreenSize: deviceScreenSize,
                                       // In-flight captures not yet in the pocket, so the table's `index / total`
                                       // total matches the viewfinder badge's shared on-table count (wave-lt-count).
                                       processingCount: model.processingCount,
                                       // Feed the Light Table's heads-up status strip the mic mute state, so its
                                       // HUD matches the pill (the toggle states come from the shared
                                       // LightTableSession inside the table itself). Model B refactor: no glyph
                                       // rotation is threaded — the UI auto-rotates and glyphs stay upright.
                                       micEnabled: settings.micEnabled,
                                       // The Light Table card's Mute toggle flips the SAME setting the viewfinder
                                       // does; the onChange(of: settings.micEnabled) below applies the audio session.
                                       onMicToggle: { settings.micEnabled.toggle() },
                                       onPowerOff: { withAnimation(.easeInOut(duration: 1.0)) { model.showReview = false } },
                                       // MODE B — the import handler the Light Table's two entry points (the empty-table
                                       // on-glass CTA + the card's Import action) call. Routes a picked batch through the
                                       // model, which resolves context like the camera, recognises + obscures + seals each
                                       // image, and appends it to this open Light Table session.
                                       onImport: { images, onProgress, onTick in await model.importImages(images, onProgress: onProgress, onTick: onTick) },
                                       // MODE B — finish-current-then-stop for the attended import (ADR-0026, item #19).
                                       onCancelImport: { model.cancelImport() },
                                       // K36b — the SAME leading system controls (myClick + Settings) the viewfinder
                                       // pill carries, threaded onto the Light Table pill so they are reachable
                                       // regardless of surface. Built from the SAME `clicksPresentation` +
                                       // `actionableCounts` + `connectivity` sources; `onMyClick` / `onSettings`
                                       // route through THIS view's `showHub` / `showOfflineOptions` / `showSettings`
                                       // destinations, which stay mounted while the Light Table overlay is up.
                                       systemControls: viewfinderSystemControls,
                                       // X29 — Hub / Settings / offline dialogs cover LT; silence strip face taps.
                                       externalModalPresented: showHub || showSettings || showOfflineOptions)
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
        // THE FLOATING NAV CHIPS (My Clicks + Settings) that used to sit top-trailing here were MOVED onto the
        // floating toolbar in K36 (see `systemControls` on the `FloatingToolPill` overlay below), so they are
        // reachable on every surface the pill spans, not just the viewfinder. Nothing renders here now.
        // THE TRANSIENT FAIL-CLOSED BANNER (Slice 3 → Slice 4). The thin top capsule carries the PLACE-bound
        // outcomes with no in-app fix (`.outOfPremises`, `.premisesUnavailable`): a loud, non-blocking,
        // button-less capsule. The DURABLE outcomes (signed out / empty roster / no active Click) AND the
        // recoverable `.decryptFailed` (issue #325) are surfaced by the honest soft-gate CARD below instead.
        // It is `.allowsHitTesting(false)` so it never eats a shutter / pill touch, and hidden during the
        // Light Table review. `nudge.style == .banner` is the only thing on this surface now.
        .overlay(alignment: .top) {
            if !model.showReview, nudge.style == .banner {
                Text(nudge.message)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.62), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityLabel("Recognition unavailable. \(nudge.message)")
            }
        }
        // THE FAIL-LOUD UNDECRYPTABLE-ENROLMENT BANNER (#457). A SEPARATE, non-blocking, informational
        // capsule shown whenever one or more enrolled faces held the group key on this device but would
        // not decrypt — an orphaned/corrupt enrolment that would otherwise be silently obscured like a
        // stranger. INDEPENDENT of the fail-closed `nudge` above: recognition can be `.ready` AND still
        // carry an undecryptable person, so this shows even on the healthy path. Reuses the same capsule
        // styling; offset further down so it never overlaps the transient banner when both are present.
        // `.allowsHitTesting(false)` so it never eats a shutter/pill touch; hidden during the review.
        .overlay(alignment: .top) {
            if !model.showReview, let message = model.undecryptableBanner {
                Text(message)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.62), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
                    .padding(.horizontal, 24)
                    // Sit below the transient fail-closed banner: when both show, this one is the second
                    // line down rather than stacked on top of it. Harmless extra offset when it's alone.
                    .padding(.top, nudge.style == .banner ? 64 : 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityLabel(message)
            }
        }
        // THE FAIL-LOUD ORPHANED-CLICK BANNER (ADR-0019 Option D, #495). A THIRD, separate, non-blocking
        // informational capsule shown when one or more of the photographer's Clicks have opted-in people
        // on the wire but this device holds NO group key for them — the lost-device-identity-key orphan,
        // where the whole Click vanishes and is otherwise indistinguishable from "nobody opted in." A
        // DIFFERENT case + fix from the #457 banner above (whole-Click "no key," fix = re-join/re-admit),
        // and INDEPENDENT of the fail-closed `nudge` (recognition can be `.ready` from other Clicks AND
        // still carry an orphaned one). Same capsule styling; offset ONE MORE line down so it never
        // overlaps the #457 banner or the transient banner. `.allowsHitTesting(false)`; hidden in review.
        .overlay(alignment: .top) {
            if !model.showReview, let message = model.orphanedClickBanner {
                Text(message)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.62), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
                    .padding(.horizontal, 24)
                    // Sit below BOTH the transient fail-closed banner and the #457 undecryptable banner:
                    // when all three show, this is the third line down. The base offset clears the
                    // transient banner (when present); the extra +56 clears the #457 banner (when present).
                    .padding(.top, (nudge.style == .banner ? 64 : 8) + (model.undecryptableBanner != nil ? 56 : 0))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityLabel(message)
            }
        }
        // (The old standalone contributing-Clicks report chip lived here. Clicks UX wave 2 merged it into
        // the Clicks PILL + dropdown in the nav cluster above: the pill shows the contributing COUNT and
        // its dropdown lists each contributing Click. One control, no overflow into the nav buttons.)
        // THE SOFT-GATE CARD (Slice 4). Mounted BEFORE the floating tool pill overlay below, so it renders
        // UNDER the pill in the z-order and can never trap the draggable pill; anchored to the BOTTOM but
        // padded clear of the control bar so it never overlaps the shutter. Shown only for a `.card` nudge
        // (the durable outcomes) and hidden during the Light Table review. The transient banner above and
        // this card are mutually exclusive by construction (a given outcome maps to exactly one style).
        .overlay(alignment: .bottom) {
            // #F12: also gated by `!session.isGateUp` so the soft-gate card never flashes on this second
            // surface while the app-level sign-in gate is still up (restoring / signed out). The gate is
            // the honest surface during restore; this card belongs to the live, gate-down viewfinder.
            // `session` is an @EnvironmentObject, so a `gate` change re-renders this and clears the card.
            if !model.showReview, !session.isGateUp, nudge.style == .card {
                softGateCard(nudge)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.rosterOutcome)
        // The fail-loud undecryptable banner (#457) changes independently of `rosterOutcome`, so it gets
        // its own animation key — it fades in/out on the same easeInOut as the fail-closed banner.
        .animation(.easeInOut(duration: 0.25), value: model.undecryptableBanner)
        // The fail-loud orphaned-Click banner (ADR-0019 Option D, #495) also changes independently, so it
        // gets its own animation key — same easeInOut as the other two banners.
        .animation(.easeInOut(duration: 0.25), value: model.orphanedClickBanner)
        // The soft-gate card's CTA destinations (Slice 4), driven separately from the nav-chip links so
        // the card can push without touching them. People is wired EXACTLY like the People chip (same
        // store, pipeline, and async refresh-on-change); SignIn binds the shared session. A successful
        // sign-in / enrol re-fires refreshRoster() via the app's existing triggers, clearing the card.
        .navigationDestination(item: $nudgeRoute) { route in
            switch route {
            case .signIn:
                SignInView(session: session)
            case .people:
                RosterListView(
                    store: model.store,
                    pipeline: DefaultRecognitionPipeline(threshold: rosterMatchThreshold),
                    rosterGeneration: localRosterGenerationValue,
                    onChange: { Task { await model.refreshRoster() } })
            }
        }
        // K36: Settings pushed from the toolbar's Settings button (moved off the old top-menu nav chip). The
        // pill is an overlay, not a NavigationLink context, so its tap flips `showSettings` and this pushes the
        // SAME `SettingsView` the old chip did — dev builds hand it the live RosterStore + viewfinder model so
        // the developer section works exactly as before; release builds get the parameterless view.
        .navigationDestination(isPresented: $showSettings) {
            #if MYCLICK_DEVELOPER
            SettingsView(settings: settings, rosterStore: model.store, viewfinder: model)
            #else
            SettingsView(settings: settings)
            #endif
        }
        // THE MY CLICKS HUB (item 19) — presented as a sheet from the My Clicks button. It folds the old
        // dropdown, the standalone manage screen, and the Family chip into one list: all Clicks grouped by
        // recognition status, with eye-toggle / people-count / owed-badge / share per row, the family row
        // opening the enrol page, and "+ Add a Click" in its title bar. It shares the viewfinder's
        // `actionableCounts` so the button's summed badge and the hub's per-row badges read one source.
        .sheet(isPresented: $showHub) {
            MyClicksHubView(model: model,
                            session: session,
                            counts: actionableCounts,
                            rosterMatchThreshold: rosterMatchThreshold,
                            accountGeneration: localRosterGenerationValue)
                // Inject the environment the hub's pushed destinations read (ClickDetailView +
                // RosterListView bind `session`; RosterListView also reads `settings`), so they resolve
                // even if the sheet doesn't inherit the presenter's environment on every iOS minor.
                .environmentObject(session)
                .environmentObject(settings)
                // The sheet drops the root's RosterAuthority on those same iOS minors, so re-inject it too —
                // the hub's pushed ClickDetailView binds `@EnvironmentObject RosterAuthority` for the opt-in
                // picker's reinstall-healed people (Phase 1). Without this, opening My Clicks -> a Click would
                // crash ("No ObservableObject of type RosterAuthority found"). Re-injecting also lets the hub
                // hand ClickDetailView the AUTHORITY's observed `people` (no explicit closure) instead of a
                // raw store snapshot, so the picker shows the healed list straight after a reinstall.
                .environmentObject(roster)
                // The sheet doesn't inherit the root's live-frame store on every iOS minor, so re-inject it
                // here too — the hub and everything pushed from it (Clicks list/detail, roster, premises,
                // create-Click) then frost the REAL camera feed like the rest of the card screens.
                .liveFrameStore(model.liveFrameStore)
                // Likewise the user's card-transparency setting: re-inject it so the hub's cards (and
                // everything pushed from it) honour the slider. `settings` is observed here, so a live
                // drag re-renders this sheet content with the new opacity.
                .cardSurfaceOpacity(settings.cardOpacity)
        }
        // X39 — a presented SHEET covers the camera without unmounting this view, so `onDisappear` (the
        // push signal) never fires for it and it must declare its cover explicitly. This is the path
        // behind the reported stutter: the hub sheet, then a Click's detail pushed inside the hub's own
        // stack, with the camera still pumping frames into three observers underneath the whole thing.
        .coversCameraPreview(showHub, model: model, token: "viewfinder.hub")
        // Offline Mode (K14): the reconnect dialog, the "Offline mode engaged" banner, and the
        // enter/exit observation, folded into ONE modifier so this large body stays type-checkable.
        .modifier(OfflineModeChrome(
            connectivity: connectivity,
            showOfflineOptions: $showOfflineOptions,
            showOfflineBanner: $showOfflineBanner,
            showHub: $showHub,
            bannerTopPadding: deviceSafeArea.top + 44))
        // THE FLOATING TOOL PILL on the viewfinder — redesign: L1 Capture mode + Misc (Mic promotes on
        // video|live). No chevron / no bottom card. Mounted only while the Light Table is NOT covering.
        .overlay {
            if !model.showReview {
                GeometryReader { proxy in
                    FloatingToolPill(
                        surface: .viewfinder,
                        tools: [],
                        safeFrame: pillSafeFrame(proxy: proxy),
                        coordinateSpaceName: Self.viewfinderPillSpace,
                        restFor: { settings.pillRest(for: $0, orientation: $1) },
                        onRestChanged: { settings.setPillRest($2, for: $0, orientation: $1) },
                        systemControls: viewfinderSystemControls,
                        chrome: PillChromeBuilders.viewfinder(
                            captureMode: model.captureMode,
                            isRecording: model.isRecordingVideo
                                && CaptureModeRouting.showsRecordingStopAffordance(
                                    modeRawValue: model.captureMode.rawValue),
                            micEnabled: { settings.micEnabled },
                            onMicToggle: { settings.micEnabled.toggle() },
                            onSelectMode: { model.captureMode = $0 },
                            nav: PillChromeBuilders.NavInputs(from: viewfinderSystemControls)
                        ),
                        composeEnv: PillComposeEnv(
                            surface: .viewfinder,
                            mode: model.captureMode.rawValue
                        )
                    )
                    .coordinateSpace(name: Self.viewfinderPillSpace)
                }
                .ignoresSafeArea()
            }
        }
        .onAppear {
            // X39 — the viewfinder is back on screen, so whatever was pushed over it is gone. Released
            // BEFORE `start()` so the camera comes back publishing rather than starting into a stale
            // cover. Paired with the `onDisappear` below; see the lifecycle note there.
            model.setPreviewCovered(false, token: Self.navigationCoverToken)
            model.start()
            // Slice 3 refresh trigger (appear): re-decrypt the backend roster when the viewfinder
            // appears. The cold-launch fetch in the model's init may have landed fail-closed before the
            // auth session + crypto finished bootstrapping (MyClickApp's async launch task); this catches
            // it up once the camera screen is shown. Fail-closed throughout — never reads the local roster.
            Task { await model.refreshRoster() }
            // Freshness §8 moment 1: load the server-blind owed-approval counts on appear so the My Clicks
            // button's summed badge is current the moment the camera shows. Fail-soft (keeps last-known).
            Task { await actionableCounts.load() }
            // Apply the persisted mic state so the polite (muted) audio session is in force from the
            // first frame — this is what keeps other audio playing when the camera opens.
            model.applyMicrophone(enabled: settings.micEnabled)
            // Seed the live-detection burst-suspend lever into the model from the persisted setting
            // (wave-suspend-detect). `start()` already re-sources it from UserDefaults, but pushing the
            // live `@Published` value here keeps the model in step if the toggle was flipped while the
            // camera was closed, and the `onChange` below applies any flip while the camera is live.
            model.setPauseDetectionDuringBurst(settings.pauseDetectionDuringBurst)
            // ORIENTATION DIAGNOSIS HARNESS (item 5): re-apply the persisted diagnostics flag whenever the camera
            // comes back up (e.g. after returning from Settings), so the angle/orientation logging resumes. A
            // no-op when the toggle is off; never touches the default preview path.
            model.camera.setOrientationDiagnosticsEnabled(settings.showOrientationDiagnostics)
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
            // Visual rig: under `-ClicksPillOpen`, auto-present the My Clicks hub shortly after launch so a
            // camera-less sim screenshot captures the OPEN hub with no manual tap. Launch-arg gated,
            // DEBUG-only, no-op on a normal launch.
            if ProcessInfo.processInfo.arguments.contains("-ClicksPillOpen") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { showHub = true }
            }
            #endif
        }
        // CAMERA LIFECYCLE IS SCENE-DRIVEN, NOT DISAPPEAR-DRIVEN (item 6). We deliberately do NOT
        // `model.stop()` here: `onDisappear` fires whenever a card screen is PUSHED onto the NavigationStack
        // (Settings, People, Clicks, premises) — the viewfinder root disappears under the push — and tearing
        // AVFoundation down on every push would make each return pay a full camera restart. The session is
        // torn down when the SCENE leaves `.active` (the onChange below), so a genuine background still
        // releases the camera and GPS while a navigation push does not. `camera.start()`/`camera.stop()` are
        // idempotent (guarded by `session.isRunning`).
        //
        // WHAT A PUSH *DOES* DO NOW (X39): it declares a COVER over the preview. This exact `onDisappear` is
        // the app's general "a card screen went over the camera" signal — it needs no per-screen wiring, so
        // every current and future push is handled — and it stops the frame pump publishing at all while the
        // camera cannot be seen. When X39 was written that publish landed on a `@Published displayImage` on
        // `ViewfinderModel` with three wholesale observers above it, which is what made a slow drag on a
        // pushed screen stutter (~7 fps effective redraw, main-thread starvation). AF99c has since moved the
        // per-frame state onto `LivePreviewStore`, so that particular invalidation storm is already gone;
        // what a cover still saves is the far end of the pipe — the full-screen preview `Image` rebuilt from
        // a fresh `CGImage` at 18 Hz, the recognised-face overlay, and the frosted re-blur — none of which
        // anything on screen can show while a card is over them.
        //
        // THE CONSEQUENCE, AND IT IS DELIBERATE: the frosted `FrostedViewfinderBackdrop` behind those cards
        // reads the shared `liveFrameStore`, which now FREEZES on its last frame for as long as the card is
        // up, instead of drifting at 1 Hz (`LiveFrameStore.backdropRefreshInterval`). This reverses the
        // earlier item-6 intent of keeping the backdrop live behind a push. Carl approved the trade
        // explicitly: a still backdrop behind a screen the user is reading is worth a smooth scroll, and it
        // is far cheaper than a second downscaled-thumbnail pipeline built only to keep it moving. The cover
        // is released in `onAppear` above, so the feed resumes the moment the camera is back on screen.
        .onDisappear {
            model.setPreviewCovered(true, token: Self.navigationCoverToken)
            model.stopLocationUpdates()
        }
        // Slice 3 refresh trigger (foreground): re-decrypt the backend roster whenever the app returns to
        // the foreground. A backgrounded app may have signed in / switched Click / had its session
        // refreshed; coming back re-fetches fail-closed so the recognition roster is current. Never reads
        // the local plaintext roster — a failure simply yields the empty (everyone-obscured) snapshot.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // Camera lifecycle (item 6): re-start the session on return to the foreground. Idempotent
                // (a no-op if it is already running because we never stopped it across a navigation push),
                // so this only does real work after a true background teardown. This is the start side of
                // the scene-driven lifecycle that replaced the disappear-driven `model.stop()`.
                model.start()
                Task { await model.refreshRoster() }
                // Freshness §8 moment 1: refresh the owed-approval counts on foreground so the button
                // badge is current when the user returns. Fail-soft (last-known on a failed fetch).
                Task { await actionableCounts.load() }
            } else {
                // Leaving the foreground (background / inactive): the camera is no longer the active
                // recognition surface. Tear the session down here (item 6) — this is now the ONLY place the
                // camera stops, so a navigation push keeps it live (and the card backdrop with it) while a
                // real background still releases the camera and GPS. `model.stop()` also stops GPS sampling
                // immediately (spec §5.2). Returning to `.active` re-runs `start()` + `refreshRoster`, which
                // re-arms location when a Click is premises-gated.
                model.stop()
            }
        }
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
        // Dismiss the My Clicks hub whenever the Light Table review surface comes up, so the hub sheet
        // never sits over the review (the table vends its own chrome). Re-opening is a deliberate tap.
        .onChange(of: model.showReview) { _, isReviewing in
            if isReviewing { showHub = false }
        }
        .onChange(of: model.lastError) { _, newValue in showError = (newValue != nil) }
        .alert("Capture failed", isPresented: $showError) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
        // Distinct permission-denied path (#299): a denied camera gets an Open-Settings affordance — the
        // user can actually act on this — instead of the dead-end "Capture failed" alert above.
        .onChange(of: model.cameraAccessDenied) { _, denied in showCameraAccessDenied = denied }
        .alert("Camera access needed", isPresented: $showCameraAccessDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
                model.cameraAccessDenied = false
            }
            Button("Not now", role: .cancel) { model.cameraAccessDenied = false }
        } message: {
            Text("myClick needs the camera to take photos. Turn it on in Settings.")
        }
    }
}

/// The VIDEO recording HUD (spec: "Recording HUD"): a distribution-cap COUNTDOWN beside a resolution badge.
/// It counts the cap's seconds down to `0:00`, then continues into NEGATIVE RED (`-0:03`, `-0:12`, …). The clip
/// is NEVER auto-stopped — the red only signals "past here it won't distribute in full". Both the countdown and
/// the badge read the single `StreamDistributionCap`, so a future bolt-on that lifts the cap moves both here.
/// Mounted only for Video, never Live (Live auto-stops with still-like chrome).
private struct RecordingCapCountdownHUD: View {
    let startedAt: Date
    private let cap = StreamDistributionCap.current

    var body: some View {
        TimelineView(.periodic(from: startedAt, by: 1)) { context in
            let elapsed = context.date.timeIntervalSince(startedAt)
            let remaining = RecordingCountdown.remainingWholeSeconds(elapsed: elapsed, cap: cap)
            let overCap = RecordingCountdown.isOverCap(remainingWholeSeconds: remaining)
            HStack(spacing: 8) {
                Text(RecordingCountdown.label(remainingWholeSeconds: remaining))
                    .font(.system(.body, design: .monospaced).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(overCap ? Color.red : .white)
                Text(cap.resolutionBadge)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.18), in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.55), in: Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recording countdown, \(cap.resolutionBadge)")
    }
}
