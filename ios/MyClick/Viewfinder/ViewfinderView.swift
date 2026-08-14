import SwiftUI
import UIKit
import RecognitionKit

/// Live white markers over the recognised faces in the viewfinder (the "trust display"). For each
/// recognised face it maps the face rect (image-pixel coords) into the Format presentation rect
/// (export-crop → full-width active frame) — or classic `scaledToFit` when no Format aspect is set —
/// then draws a thin white rounded-rect outline hugging the face and the person's name in white just
/// below it, with a subtle dark backing for legibility. When a Format aspect is active, boxes are
/// clipped to that center crop (same geometry as the preview masks / export crop) so markers never
/// sit in the dimmed letterbox. Restrained on purpose (thin line, small label) so several recognised
/// faces don't clutter. `.allowsHitTesting(false)` so it never intercepts the shutter tap. This is
/// overlay UI over already-computed per-frame data — it adds NO detection or embedding to the frame
/// loop, and is never baked into the saved photo.
private struct RecognisedFaceOverlay: View {
    let faces: [RecognisedFace]
    let imageSize: CGSize
    /// Active Format aspect. Nil keeps full-sensor markers (hosts / tests without Format).
    var aspect: CaptureAspectRatio? = nil

    var body: some View {
        GeometryReader { proxy in
            let display = proxy.size
            let visibleFaces: [RecognisedFace] = {
                guard let aspect else { return faces }
                return CaptureAspectFaceMarkers.facesInActiveFrame(
                    faces, imageSize: imageSize, aspect: aspect)
            }()
            let presentation: (presentedImage: CGRect, active: CGRect) = {
                guard let aspect else {
                    let fitted = CaptureAspectMaskGeometry.fittedImageRect(
                        imageSize: imageSize, in: display)
                    return (fitted, CGRect(origin: .zero, size: display))
                }
                return CaptureAspectMaskGeometry.presentation(
                    imageSize: imageSize, viewSize: display, aspect: aspect)
            }()
            ZStack {
                ForEach(Array(visibleFaces.enumerated()), id: \.offset) { _, face in
                    let r: CGRect = {
                        if aspect != nil {
                            return CaptureAspectMaskGeometry.displayRect(
                                forImageRect: face.rect,
                                imageSize: imageSize,
                                presentedImage: presentation.presentedImage)
                        }
                        return faceOverlayRect(
                            faceRect: face.rect, imageSize: imageSize, in: display)
                    }()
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
            .frame(width: display.width, height: display.height, alignment: .topLeading)
            .clipShape(Path(presentation.active))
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
/// Format presentation (full-width active frame + export-crop zoom) owns framing when
/// `formatAspect` is set; otherwise classic `scaledToFit`. The NO-FRAME branch used to be an
/// unconditional spinner, so a denied camera showed a spinner on black forever, with the explanation
/// and the route to Settings living in a modal alert that vanished on the first dismissal and never
/// came back. The no-frame branch now switches on `cameraState` and draws the message inline, where
/// it cannot be dismissed away.
///
/// Internal rather than private so `LivePreviewContentTests` can host it directly and assert the message
/// actually reaches pixels — the denied state is otherwise unreachable from a test host, and on a Simulator
/// (which has no camera) `SimRig` seeds a frame that frame-first would correctly draw instead.
struct LivePreviewLayer: View {
    @ObservedObject var store: LivePreviewStore
    /// WHERE THE CAMERA IS — a plain `let`, deliberately NOT an `@ObservedObject` of `ViewfinderModel`.
    /// Observing the model here would undo the measured AF99c fix this whole view exists for: this layer
    /// re-renders once per delivered frame, so anything it observes gets read at 18 fps, and the model is
    /// exactly what must not be. A value passed in changes only when the state genuinely changes (about
    /// once per camera open), and the parent's body pass is what carries it.
    let cameraState: CameraAccessState
    /// Active Format aspect (workline AR). Nil skips the preview masks (tests / no-format hosts).
    var formatAspect: CaptureAspectRatio? = nil

    var body: some View {
        // FRAME-FIRST. The frame is checked BEFORE the state, so a delivered frame always draws no matter
        // what `cameraState` says. This deliberately diverges from the enrolment viewport
        // (`CaptureViewport.viewport`), which switches on the state first. On the app's PRIMARY surface the
        // asymmetry of the two failure modes decides it: a stale message over a live camera is a black
        // screen where the product is, while a stale frame under a correct state is a moment of lag. So the
        // pixel evidence outranks the bookkeeping — no state value, however wrong, can black out a working
        // camera. (The bookkeeping is still kept honest at the source: `start()` re-arms the state on every
        // open, and the input-failure delegate drops the frame so the message below is reachable.)
        if let img = store.displayImage {
            let imageSize = CGSize(width: img.width, height: img.height)
            GeometryReader { geo in
                let presented: CGRect = {
                    if let formatAspect {
                        return CaptureAspectMaskGeometry.presentation(
                            imageSize: imageSize, viewSize: geo.size, aspect: formatAspect
                        ).presentedImage
                    }
                    return CaptureAspectMaskGeometry.fittedImageRect(
                        imageSize: imageSize, in: geo.size)
                }()
                ZStack(alignment: .topLeading) {
                    Image(decorative: img, scale: 1, orientation: .up)
                        .resizable()
                        .frame(width: presented.width, height: presented.height)
                        .position(x: presented.midX, y: presented.midY)
                    // Live "trust display" — never baked into the saved photo.
                    RecognisedFaceOverlay(
                        faces: store.recognisedFaces,
                        imageSize: imageSize,
                        aspect: formatAspect)
                    // Format masks — full-width active frame; letterbox only in portrait.
                    if let formatAspect {
                        ViewfinderAspectMaskOverlay(
                            imageSize: imageSize,
                            aspect: formatAspect)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
            }
            // Full-bleed so presentation fits the WHOLE screen, matching the black background's
            // .ignoresSafeArea() (build 52 fix for landscape safe-area shrinkage).
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        } else {
            // NO FRAME. This branch runs ONLY when `store.displayImage == nil`, which is what makes it the
            // one safe home for a message on this screen: it is structurally incapable of covering a live
            // frame. (A sibling in `ViewfinderView.body`'s ZStack would not be — it would overlay whatever
            // the preview happens to be showing.)
            switch cameraState {
            case .denied:
                cameraMessageState(.denied)
            case .noInput:
                cameraMessageState(.unavailable)
            case .starting, .running:
                // Fail-closed: show nothing recognisable until a processed (safe) frame exists. `.running`
                // reaches here whenever the camera is delivering but the processor has not yet produced a
                // frame that is safe to show — the spinner is the correct answer to that, not a message.
                ProgressView().tint(.white)
            }
        }
    }

    /// One no-camera message, laid out from its `CameraMessage`. Ported from `CaptureViewport`'s pair of
    /// denied / unavailable states — same icon size, same spacing, same voice — so the two camera surfaces
    /// fail the same way. The only structural difference between the two messages is the button, and that
    /// is carried by the copy (`opensSettings`) rather than by two near-identical view builders.
    private func cameraMessageState(_ message: CameraMessage) -> some View {
        VStack(spacing: 16) {
            Image(systemName: message.icon)
                .font(.system(size: 40)).foregroundStyle(.white.opacity(0.85))
            Text(message.headline)
                .font(.headline).foregroundStyle(.white)
            Text(message.body)
                .font(.subheadline).multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.85)).padding(.horizontal, 28)
            if message.opensSettings {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .accessibilityIdentifier(message.accessibilityIdentifier)
    }
}

/// THE NO-CAMERA COPY, as data rather than as literals buried in a view body.
///
/// Two reasons it lives out here. First, this is user-facing copy on a product whose voice is a deliberate
/// thing (plain English, slightly warm, honest about limits) — copy that can be read, reviewed, and
/// diffed on its own is copy that stays in voice. Second, SwiftUI renders `Text` into a drawing layer
/// rather than into inspectable subviews, so string literals inside a `body` are effectively untestable;
/// pulled out here, the exact words a user reads are asserted directly by `LivePreviewContentTests`.
struct CameraMessage: Equatable {
    let icon: String
    let headline: String
    let body: String
    /// Whether this message earns an Open-Settings button. True for denied ONLY — see `unavailable`.
    let opensSettings: Bool
    let accessibilityIdentifier: String

    /// Permission denied or restricted: the one no-camera state the user can actually fix, so it is the
    /// one that gets a button. The body says what the camera is FOR before asking for it back — a
    /// permission prompt that re-states the bargain reads as an explanation rather than a demand.
    static let denied = CameraMessage(
        icon: "camera.fill",
        headline: "Camera access is off",
        body: "myClick needs the camera to take a photo and blur the people who aren't in your Clicks. "
            + "Turn it on in Settings and we'll pick up where we left off.",
        opensSettings: true,
        accessibilityIdentifier: "viewfinder.cameraDenied")

    /// No usable camera: absent hardware, or another app holding it. Deliberately NO button — there is
    /// nothing in Settings to turn on here, and a button that fixes nothing is worse than no button.
    ///
    /// The closing clause is not filler. This is the only warning triangle a myClick user is likely ever to
    /// meet, and on a product whose entire promise is custody of photos, an unexplained warning invites
    /// exactly the wrong inference — that something has happened to the photos they already have. It says
    /// plainly that nothing has.
    static let unavailable = CameraMessage(
        icon: "exclamationmark.triangle.fill",
        headline: "The camera isn't available",
        body: "myClick couldn't start the camera. Another app may still be holding it, or there's no "
            + "camera we can reach on this device. Closing other camera apps and reopening myClick usually "
            + "clears it — nothing you've already taken is affected.",
        opensSettings: false,
        accessibilityIdentifier: "viewfinder.cameraUnavailable")
}

/// WHAT THE LIVE PREVIEW DRAWS RIGHT NOW — the frame-first rule as a pure function, lifted out of
/// `LivePreviewLayer.body` so the invariant can be tested exhaustively without a camera, a host, or a
/// render pass. The layer's `body` is the same decision expressed in views; this is the decision itself.
///
/// The ordering IS the contract: `hasFrame` is consulted before `cameraState`, so every state maps to
/// `.frame` when a frame is present. `LivePreviewContentTests` cross-products all four states against both
/// frame conditions to hold that.
enum LivePreviewContent: Equatable {
    /// A delivered, already-obscured frame — always drawn when one exists, whatever the state says.
    case frame
    /// No frame yet and no failure: the fail-closed spinner. Covers `.starting` AND `.running`, because a
    /// running camera whose processor has not yet produced a safe frame must show a spinner, not a message.
    case spinner
    /// Permission denied or restricted — message plus an Open-Settings button.
    case denied
    /// No usable camera input — message, no button.
    case unavailable

    static func resolve(hasFrame: Bool, cameraState: CameraAccessState) -> LivePreviewContent {
        // FRAME FIRST — before any look at the state. See `LivePreviewLayer.body`.
        if hasFrame { return .frame }
        switch cameraState {
        case .denied:             return .denied
        case .noInput:            return .unavailable
        case .starting, .running: return .spinner
        }
    }

    /// The message this content displays, or nil when it draws a frame or a spinner instead. The single
    /// mapping from "what is on screen" to "which words" — `LivePreviewLayer` switches on the state and
    /// this returns the same answer, so a test can pin the pairing without a render pass.
    var message: CameraMessage? {
        switch self {
        case .denied:          return .denied
        case .unavailable:     return .unavailable
        case .frame, .spinner: return nil
        }
    }

    /// Whether capture chrome (the shutter + the flip button) is coherent alongside this content. False for
    /// the two message states: a shutter drawn over a message that says there is no camera promises
    /// something the app cannot do. The floating pill is NOT gated on this — it is the navigation hub to the
    /// Stream and the Light Table, both of which work perfectly well without a camera, and stranding the
    /// user away from their own photos would be a worse failure than the one being reported.
    var showsCaptureChrome: Bool {
        switch self {
        case .frame, .spinner:     return true
        case .denied, .unavailable: return false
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

/// WHETHER THE CAMERA'S OWN FLOATING CHROME MAY BE MOUNTED (C24b) — the routing decision, pulled out of the body
/// so it can be pinned by a test rather than read off a view hierarchy.
///
/// TWO INDEPENDENT REASONS THE CAMERA MUST HAVE NO TOOLBAR, and conflating them is what shipped the defect:
///
///   * `showsInPlaceReview` — this view's OWN Light Table overlay is up (`model.showReview`). That flag hides the
///     camera chrome AND mounts a `LightTableView` inside this body, which is why the ring must never set it: the
///     ring owns the Light Table as a PEER SURFACE, and setting `showReview` would stand up a SECOND table under
///     the ring's own. So the flag stayed false on every ring cross, and with it the camera's toolbar stayed
///     mounted under the Light Table — invisible, but still planting `ChromeTouchClaim`s over the picture at its
///     persisted rest position. A full-width dead band, which MOVED WHEN THE CAMERA PILL WAS DRAGGED.
///   * `isTheSurfaceOnScreen` — the ring is showing some OTHER surface. `ViewfinderView` stays deliberately
///     mounted underneath (the camera warms up there; unmounting it is a much larger behaviour change), but
///     nothing it draws is visible, so nothing it draws may own a touch.
///
/// The second reason is the one that had no signal. It has one now: `ViewfinderView.isActiveSurface`, fed from
/// the same `RingNavShell` surface state that drives `OrientationGate`'s mask.
enum ViewfinderChromeMount {
    static func showsFloatingChrome(isTheSurfaceOnScreen: Bool, showsInPlaceReview: Bool) -> Bool {
        isTheSurfaceOnScreen && !showsInPlaceReview
    }
}

struct ViewfinderView: View {
    @ObservedObject var model: ViewfinderModel
    @ObservedObject var queue: ReviewQueue
    @ObservedObject var settings: AppSettings
    /// WHETHER THE CAMERA IS THE SURFACE THE SHELL IS ACTUALLY SHOWING (C24b).
    ///
    /// `RingNavShell` keeps this view mounted as its always-present base layer — the camera warms up there and is
    /// not torn down on every cross — so "mounted" and "on screen" are different facts here, and only the shell
    /// knows the second one. It feeds this from the same `surface` state that drives `OrientationGate`'s mask on
    /// every surface change; `true` while the camera room is showing, `false` while the Stream or the Light Table
    /// covers it.
    ///
    /// Defaults to `true` so the hosts that mount this view AS the whole screen (`CameraStreamShell` and the
    /// `ShutterFeedbackRig` / `ClicksPillRig` sim rigs) are unchanged and need no argument.
    var isActiveSurface: Bool = true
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

    // MARK: - Zoom chrome (variant G)
    //
    // Preference: `settings.showZoomPill` (Settings › Viewfinder › Show zoom pill, default On).
    // Capsule / shutter observe `model.zoom` (owned by ViewfinderModel; shared Photo/Video/Live).
    // Zoom-mode capsule tap → optical preset expand (not modal coach).
    // EV-mode capsule tap → exposure coach.

    /// Exposure coach overlay (EV-mode pull tap). Discovery: each pull tap may present again.
    @State private var showZoomCoach = false
    /// Optical preset chips expanded from the pull (zoom mode). Stay until chip / outside tap.
    @State private var pullPresetsExpanded = false
    /// Pull-expand tip — same EV coach card (icon/title/body), no Got it; ~1s.
    @State private var showPullDragHint = false
    @State private var pullDragHintTask: Task<Void, Never>?
    /// Capsule (+ expanded presets) frame in `ViewfinderZoomCoordinateSpace` — gesture ignore rect.
    @State private var zoomCapsuleFrame: CGRect = .zero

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

    /// Whether the capture chrome (the shutter + flip cluster and its landscape scrim) should be mounted.
    /// False exactly when `LivePreviewLayer` is drawing a "no camera" message in place of the preview, so
    /// the two can never disagree — both derive from the SAME `LivePreviewContent.resolve`, which is why
    /// that resolver is a pure function rather than logic buried in a view body.
    ///
    /// Reads `model.livePreview.displayImage` for the frame test. `ViewfinderView` does NOT observe that
    /// store (AF99c — observing it here would repaint the whole shell at 18 fps); this is a plain read
    /// inside a body pass that some OTHER published change already triggered. The consequence is that the
    /// chrome's return is driven by the `model.cameraState` flip to `.running`, which is published on the
    /// first frame and therefore lands in the same beat — not by the frame arrival itself.
    private var captureChromeVisible: Bool {
        LivePreviewContent.resolve(hasFrame: model.livePreview.displayImage != nil,
                                   cameraState: model.cameraState).showsCaptureChrome
    }

    /// Padded pull-wrap hit rect for the zoom gesture ignore list (capsule + expanded presets).
    private var zoomCapsuleIgnoredRects: [CGRect] {
        guard zoomCapsuleFrame.width > 1, zoomCapsuleFrame.height > 1 else { return [] }
        return [zoomCapsuleFrame.insetBy(dx: -12, dy: -10)]
    }

    /// Brief coach-card tip after zoom-mode pull expand (~1s; clears on any touch).
    private func flashPullDragHint() {
        pullDragHintTask?.cancel()
        showPullDragHint = true
        pullDragHintTask = Task { @MainActor in
            try? await Task.sleep(
                nanoseconds: UInt64(PullExpandDragTipTiming.visibleSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            showPullDragHint = false
        }
    }

    private func clearPullDragHint() {
        pullDragHintTask?.cancel()
        pullDragHintTask = nil
        if showPullDragHint { showPullDragHint = false }
    }

    private func collapsePullPresets(clearHint: Bool) {
        if pullPresetsExpanded {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                pullPresetsExpanded = false
            }
        }
        if clearHint { clearPullDragHint() }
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
                    shutterWithCountdownDigit(axis: .vertical)
                    Spacer()
                    flipButton
                } else {
                    flipButton
                    Spacer()
                    shutterWithCountdownDigit(axis: .vertical)
                    Spacer()
                    Color.clear.frame(width: 56, height: 56)
                }
            }
        } else {
            HStack {
                flipButton
                Spacer()
                shutterWithCountdownDigit(axis: .horizontal)
                Spacer()
                Color.clear.frame(width: 56, height: 56)
            }
        }
    }

    /// Shutter plus the self-timer digit stacked toward the frame centre when counting down.
    @ViewBuilder private func shutterWithCountdownDigit(axis: Axis) -> some View {
        let counting = model.isSelfTimerCountingDown
        let digit = SelfTimerCountdownDigit(remainingSeconds: model.selfTimerCountdownRemaining)
        if axis == .horizontal {
            VStack(spacing: 10) {
                if counting { digit.allowsHitTesting(false) }
                shutterButton
            }
        } else {
            // Landscape: digit sits toward screen centre, beside the shutter on the cluster axis.
            VStack(spacing: 10) {
                if counting { digit.allowsHitTesting(false) }
                shutterButton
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
            // Mode icon only — zoom readout is pull-capsule (not on shutter).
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

    /// Match threshold for the enrolment-side RosterListView pipeline, read live per render via
    /// `AppSettings.operatingMatchThreshold` — the ONE flag-branch resolution site (DUPC-7): dev flag
    /// present, the live Settings > Developer slider override so enrolment matching tracks the same value
    /// as the camera; absent, the calibrated `RecognitionConfig.default.matchThreshold` constant. Moved
    /// here from MyClickApp in Layer 1 (floating tool pill) along with the nav chips.
    private var rosterMatchThreshold: Double {
        settings.operatingMatchThreshold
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

    /// The viewfinder's pill tools — TOGGLES ONLY today (the card has no actions on this surface). The MIC
    /// toggle moved here off the old bottom-bar button: tapping the card's Mic tile flips `settings.micEnabled`
    /// exactly as the removed button did (the `onChange` below applies it live via `model.applyMicrophone`).
    /// The always-on status strip is gone (item A) — the merged toolbar's mic glyph is both the live state
    /// read and the one-tap control; the card's Mic tile is the same toggle. Normal Mode (the only OTHER
    /// viewfinder tool on the roadmap) is a separate, not-yet-built feature, OUT OF SCOPE here — adding it
    /// later is one more `PillTool` in this array.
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
    /// so the pill can never tuck under the island and become ungrabbable (the trap this layer fixes).
    /// Bottom / left / right stay free — the bar may still sit over the shutter and to the screen
    /// edges (AH3). The default spawn spot still clears the island (see `PillRest.defaultRest`).
    ///
    /// A38 — THIS USED TO CLAIM THE TOP INSET KEPT THE PILL CLEAR OF THE ISLAND "IN BOTH ORIENTATIONS", AND
    /// THAT WAS THE BUG WRITTEN DOWN AS AN INTENTION. In landscape the Island is on the SIDE, so
    /// `safeAreaInsets.top` is 0 and this inset collapses to nothing — which is fine for the Island (there is
    /// nothing up there to tuck under) but left the bar free to park on the recording countdown, which IS up
    /// there at an absolute offset. The recording band is now reserved explicitly instead of being assumed
    /// away; see `RecordingHUDBand`.
    /// Viewfinder FT host — Misc · Timer · Capture mode. Extracted so `body` type-checks.
    @ViewBuilder
    private func viewfinderFloatingToolPill(safeFrame: CGRect) -> some View {
        FloatingToolPill(
            surface: .viewfinder,
            tools: [],
            safeFrame: safeFrame,
            coordinateSpaceName: Self.viewfinderPillSpace,
            restFor: { settings.pillRest(for: $0, orientation: $1) },
            onRestChanged: { settings.setPillRest($2, for: $0, orientation: $1) },
            systemControls: viewfinderSystemControls,
            chrome: PillChromeBuilders.viewfinder(
                captureMode: model.captureMode,
                isRecording: model.isRecordingVideo
                    && CaptureModeRouting.showsRecordingStopAffordance(
                        modeRawValue: model.captureMode.rawValue),
                formatSettings: model.formatSettings,
                onFormatChanged: { model.syncCaptureFormatToSession() },
                selfTimerDelay: model.selfTimerDelay,
                onSelectSelfTimer: { model.setSelfTimerDelay($0) },
                micEnabled: { settings.micEnabled },
                onMicToggle: { settings.micEnabled.toggle() },
                onSelectMode: { model.captureMode = $0 },
                // AN5 / OCD61: pause Video + Live in the mode selector while the launch-reconcile media gate
                // is closed (stills stay available). The banner offers Retry / reset to re-enable them.
                videoAndLiveEnabled: { !model.captureReconcileBlocked },
                nav: PillChromeBuilders.NavInputs(from: viewfinderSystemControls)
            ),
            composeEnv: PillComposeEnv(
                surface: .viewfinder,
                mode: model.captureMode.rawValue
            ),
            collapseBranchTrigger: model.selfTimerChromeCollapseEpoch
        )
    }

    /// A38 / A68 — the top inset is the device-true safe inset, EXCEPT while a Video clip is rolling, where it
    /// becomes the recording HUD's whole band so the bar cannot park on the countdown. The whole decision
    /// lives in `RecordingHUDBand` (pure, tested); this is the thin call into it.
    ///
    /// IN BOTH ORIENTATIONS since A68. It was landscape-only, and portrait — the orientation people actually
    /// shoot in — overlapped the countdown by 26.33pt with only its bottom lip showing. The orientation
    /// argument is gone with the gate: `RecordingHUDBand.band` carries the difference through the top safe
    /// inset itself, which is 0 in landscape and the Island's inset in portrait.
    ///
    /// Expect the toolbar to STEP DOWN as recording starts and back as it stops. That is the accepted cost of
    /// a readable countdown; see `RecordingHUDBand`.
    private func pillSafeFrame(proxy: GeometryProxy) -> CGRect {
        let top = RecordingHUDBand.reservedTopInset(
            topSafeInset: deviceSafeArea.top,
            isRecording: model.isRecordingVideo,
            showsElapsedTimer: CaptureModeRouting.showsRecordingElapsedTimer(
                modeRawValue: model.captureMode.rawValue))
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
            // keeps the device-size capture honest.
            //
            // THE FOLLOW-UP THIS NOTE USED TO OWE ("constrain + clip the backdrop") IS DONE — A66 contained the
            // fill inside `FrostedViewfinderBackdrop` itself, so it now reports exactly the size it is proposed
            // on every treatment (pinned by `FrostedBackdropContainmentTests`). The two surviving copies inside
            // the Light Table overlay were still inflating there, which is what put the loupe frame off the
            // glass on build 2412; fixing it at the source closed this site too.
            //
            // So re-doing #216's frosted bars here is no longer blocked on a layout fix — it is now purely a
            // LOOK decision for Carl, and it stays reverted until he asks for it. What must NOT change is this
            // layer's duty as the device-truth capture below: whatever draws here has to report the real glass.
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
            // observation of `model.livePreview`. This body must NOT OBSERVE that store: it publishes once
            // per delivered camera frame, and containing that repaint to the one small view that draws it
            // is the whole fix. (`captureChromeVisible` READS `livePreview.displayImage` — a plain read
            // inside a body pass something else already triggered, not an `@ObservedObject` binding, so it
            // subscribes to nothing and the per-frame repaint still stops at the layer.) The AF99c move
            // itself was render-neutral; the no-frame branch changed later, when the camera-state message
            // replaced the unconditional spinner.
            LivePreviewLayer(
                store: model.livePreview,
                cameraState: model.cameraState,
                formatAspect: model.formatSettings.aspect(for: model.captureMode))
            // Zoom + tap-to-focus / EV gestures — above the preview, UNDER shutter / capsule / pill so
            // chrome keeps first hit rights. Peanuts + FloatingToolPill sit in RingNavShell above this view.
            // Ignore band follows physical-bottom edge.
            if captureChromeVisible {
                ViewfinderZoomGestureLayer(
                    zoom: model.zoom,
                    focus: model.focus,
                    chromeEdge: {
                        switch physicalBottomEdge {
                        case .bottom: return .bottom
                        case .leading: return .leading
                        case .trailing: return .trailing
                        }
                    }(),
                    extraIgnoredRects: zoomCapsuleIgnoredRects,
                    previewImageSize: {
                        if let img = model.livePreview.displayImage {
                            return CGSize(width: img.width, height: img.height)
                        }
                        return .zero
                    }(),
                    formatAspect: model.formatSettings.aspect(for: model.captureMode),
                    isFrontCamera: model.camera.resolvedPosition == .front,
                    onSingleTap: { point, displaySize in
                        // Self-timer: viewfinder tap cancels countdown (no capture; delay stays armed).
                        if model.isSelfTimerCountingDown {
                            model.cancelSelfTimerCountdown()
                            return
                        }
                        if showZoomCoach {
                            showZoomCoach = false
                            clearPullDragHint()
                            return
                        }
                        // Any focus tap clears a lingering pull-expand tip.
                        clearPullDragHint()
                        guard let img = model.livePreview.displayImage else { return }
                        let imageSize = CGSize(width: img.width, height: img.height)
                        let aspect = model.formatSettings.aspect(for: model.captureMode)
                        let presented = CaptureAspectMaskGeometry.presentation(
                            imageSize: imageSize, viewSize: displaySize, aspect: aspect
                        ).presentedImage
                        model.focus.handleTap(
                            at: point,
                            imageSize: imageSize,
                            displaySize: displaySize,
                            isFrontCamera: model.camera.resolvedPosition == .front,
                            presentedImageRect: presented)
                    },
                    pullPresetsExpanded: pullPresetsExpanded,
                    onDismissPullExpand: {
                        collapsePullPresets(clearHint: true)
                    })
                // Yellow reticle + AE/AF LOCK chip (overlay only — never in saved media).
                FocusReticleOverlay(focus: model.focus)
                // Temporary Zoom / Exposure glass pill (option A) — leaf host (AF99c).
                // Pull-expand tip uses coach-card chrome in a separate overlay (not this pill).
                AdjustmentBannerOverlay(
                    zoom: model.zoom,
                    focus: model.focus)
            }
            // Self-timer dim — above preview/gestures, under shutter/flip so those keep hit targets.
            // Tap cancels countdown; armed delay stays (design §8).
            if model.isSelfTimerCountingDown {
                SelfTimerCountdownDim {
                    model.cancelSelfTimerCountdown()
                }
            }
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
            //
            // HIDDEN ENTIRELY WHEN THERE IS NO CAMERA (Carl's call). A shutter drawn over a message that
            // says the camera is off promises something the app cannot deliver, and a tap on it can only
            // fail. The flip button goes with it for the same reason — there is no second camera to flip to
            // — and so does the landscape scrim, which would otherwise be a gradient shading nothing. This
            // follows `ControlPanel.body`, which collapses the whole enrolment control panel to `EmptyView`
            // on `.denied` / `.noInput` rather than hiding one control out of it.
            //
            // The floating pill deliberately STAYS (it is mounted elsewhere in this body, untouched). It is
            // the navigation hub to the Stream and the Light Table, which work perfectly well with no
            // camera; hiding it would strand the user away from photos they have already taken, which is a
            // worse failure than the one being reported.
            if captureChromeVisible {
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
                RecordingCapCountdownHUD(startedAt: started,
                                         rotationHeld: model.rotationHeldDuringRecording)
                    // A38 — the SAME number `pillSafeFrame` reserves out of the toolbar's float area. Read
                    // from one place so the HUD's position and the band kept clear for it cannot drift apart.
                    .padding(.top, RecordingHUDBand.topPadding(topSafeInset: deviceSafeArea.top))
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
        // The in-flight processing count has no dedicated viewfinder surface: it rides `onTableCount`
        // (the ring's right-edge PeanutHandle badge) and the Light Table's `/ total` (threaded below) —
        // no separate "processing N" hint or banner competing for attention.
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
        // ADR-0048 Stage 0 (#880): on a device that is NOT the account's registered one, every Click
        // looks orphaned — so this banner fires at full count and, unamended, tells the user to
        // re-join or have an admin re-admit them. That remedy is for SEQUENTIAL key loss and cannot
        // work here: the registered device's next cold launch re-wraps and undoes it. The
        // secondary-device copy supersedes it (precedence rule lives in `rosterBanner`, not here).
        .overlay(alignment: .top) {
            if !model.showReview,
               let message = ViewfinderModel.rosterBanner(
                   orphanedClickBanner: model.orphanedClickBanner,
                   isSecondaryDevice: session.isSecondaryDevice) {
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
        // Offline Mode (K14): the reconnect dialog, the "Offline mode engaged" banner, and the
        // enter/exit observation, folded into ONE modifier so this large body stays type-checkable.
        .modifier(OfflineModeChrome(
            connectivity: connectivity,
            showOfflineOptions: $showOfflineOptions,
            showOfflineBanner: $showOfflineBanner,
            showHub: $showHub,
            bannerTopPadding: deviceSafeArea.top + 44))
        // AN5 / OCD61: the launch-reconcile media gate — Video + Live paused with a loud banner + Retry
        // (and a rare, confirming journal reset) whenever §8.4 reconciliation could not prove the capture
        // scratch directory clear at launch. Stills stay available. Folded into ONE modifier so this large
        // body stays type-checkable, like the offline chrome above.
        .modifier(CaptureReconcileMediaGateChrome(
            model: model,
            bannerTopPadding: deviceSafeArea.top + 44))
        // Shared space so the capsule can publish its frame for the gesture ignore list.
        .coordinateSpace(name: ViewfinderZoomCoordinateSpace.name)
        .onPreferenceChange(ZoomCapsuleFrameKey.self) { zoomCapsuleFrame = $0 }
        // Zoom/EV pull — ONE shared control (content swaps zoom ↔ EV in place).
        // Pin to the topmost usable region under Apple chrome: ignore the parent's safe-area
        // inset so we do not double-count `deviceSafeArea.top` (that dropped the pull to the
        // letterbox / image-top band). Leading + small gutter only.
        // Mounted ABOVE the gesture layer so capsule / preset chips keep first hit rights;
        // the published wrap frame is ignored by drag/double-tap as belt-and-braces.
        // Full-glass pin so expand / zoom↔EV size changes cannot shift the top-leading origin.
        .overlay(alignment: .topLeading) {
            // AN32 (2026-07-23): restore the original capsule geometry. Commit 1613c59d rewrote this mount with
            // `.ignoresSafeArea(edges: .top)` + a `+8` top padding, which placed the pill under the status bar /
            // Dynamic Island on device (the manual `deviceSafeArea.top` pad is fragile if it lags a frame at
            // render). The plain `.overlay(alignment: .topLeading)` already resolves below the safe area, so the
            // `+56` clearance is pure extra — this is the geometry that shipped correct in de0fff46.
            if !model.showReview, captureChromeVisible {
                ViewfinderZoomCapsuleHost(
                    zoom: model.zoom,
                    focus: model.focus,
                    showZoomPill: settings.showZoomPill,
                    isPullExpanded: $pullPresetsExpanded,
                    onFlashDragHint: { flashPullDragHint() },
                    onClearDragHint: { clearPullDragHint() },
                    onShowExposureCoach: { showZoomCoach = true })
                .padding(.leading, 14)
                .padding(.top, max(deviceSafeArea.top, 12) + 56)
            }
        }
        // Pull-expand tip: same EV coach card (no Got it), non-modal — below pull + chips.
        .overlay {
            if !model.showReview, captureChromeVisible {
                PullExpandDragTipOverlay(
                    isActive: showPullDragHint,
                    safeTop: deviceSafeArea.top,
                    pullBottomY: zoomCapsuleFrame.maxY)
            }
        }
        // Exposure coach only (EV-mode pull tap). Non-modal Focus Mode coach card (no scrim).
        // Drag dismiss: `ZoomCoachGestureDismiss`. Tap-outside: gesture-layer single-tap.
        .modifier(ViewfinderZoomCoachChrome(
            showZoomPill: settings.showZoomPill,
            showCoach: $showZoomCoach,
            showReview: model.showReview,
            isExposureMode: true))
        .background {
            ZoomCoachGestureDismiss(zoom: model.zoom, focus: model.focus, showCoach: $showZoomCoach)
        }
        .onChange(of: model.showReview) { _, reviewing in
            if reviewing { collapsePullPresets(clearHint: true) }
        }
        // THE FLOATING TOOL PILL on the viewfinder — Misc · Timer · Capture mode (Mic promotes on
        // video|live). No chevron / no bottom card. Mounted only while the CAMERA IS THE SURFACE ON SCREEN.
        // Built via a helper so the root body stays under the Swift type-check budget.
        //
        // C24b — THE MOUNT IS THE ROOT FIX. This used to read `!model.showReview` alone, and the ring never sets
        // that flag (it cannot — see `ViewfinderChromeMount`), so the camera's toolbar stayed mounted underneath
        // the Light Table and kept claiming a full-width band of the picture at its persisted rest. It is the
        // ONLY camera-surface chrome that plants a `ChromeTouchClaim` (the claim rides `floatingToolsGlassChrome`
        // / `floatingToolbarSwallowsTouches`, and nothing else on this surface wears either), so gating it here is
        // both necessary and sufficient for the leak. Everything else on the camera stays gated on `showReview`
        // as before — it draws nothing that owns a touch, and the ring's camera freeze covers it anyway.
        .overlay {
            if ViewfinderChromeMount.showsFloatingChrome(isTheSurfaceOnScreen: isActiveSurface,
                                                         showsInPlaceReview: model.showReview) {
                GeometryReader { proxy in
                    viewfinderFloatingToolPill(safeFrame: pillSafeFrame(proxy: proxy))
                        // Countdown blocks FT until cancel/fire (design §9).
                        .allowsHitTesting(!model.isSelfTimerCountingDown)
                        .coordinateSpace(name: Self.viewfinderPillSpace)
                }
                .ignoresSafeArea()
            }
        }
        .onAppear {
            model.start(route: .onAppear)
            // Slice 3 refresh trigger (appear): re-decrypt the backend roster when the viewfinder
            // appears. The cold-launch fetch in the model's init may have landed fail-closed before the
            // auth session + crypto finished bootstrapping (MyClickApp's async launch task); this catches
            // it up once the camera screen is shown. Fail-closed throughout — never reads the local roster.
            Task { await model.refreshRoster() }
            // Freshness §8 moment 1: load the server-blind owed-approval counts on appear so the My Clicks
            // button's summed badge is current the moment the camera shows. Fail-soft (keeps last-known).
            Task { await actionableCounts.load() }
            // Let the model push the mic toggle back to muted when it has to — a denied microphone permission
            // (workline AN4 decision 5). `settings.micEnabled` is owned HERE, so the model can only ask.
            model.onMicrophoneReverted = { settings.micEnabled = false }
            // Apply the persisted mic state so the polite (muted) audio session is in force from the
            // first frame — this is what keeps other audio playing when the camera opens.
            //
            // `userInitiated: false`: opening the camera must NEVER pop a microphone prompt. An existing install
            // whose persisted setting says mic-on has not been asked for the microphone yet, and a prompt nobody
            // tapped for is not something a camera open gets to do — the toggle just reverts to muted, silently,
            // and the next tap on it is what asks.
            model.applyMicrophone(enabled: settings.micEnabled, userInitiated: false, route: .onAppear)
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
        // CAMERA LIFECYCLE IS SCENE-DRIVEN, NOT DISAPPEAR-DRIVEN (item 6 — keep the card-screen backdrop updating).
        // We deliberately do NOT `model.stop()` here. `onDisappear` fires whenever a card screen is PUSHED onto
        // the NavigationStack (Settings, People, Clicks, premises) — the viewfinder root disappears under the
        // push — so stopping the camera here froze the shared `liveFrameStore` on its last frame, which is what
        // the frosted `FrostedViewfinderBackdrop` behind those cards reads (the "live for a sub-second then
        // freezes" Settings bug). Leaving the session running keeps frames flowing into the store (throttled to
        // 1 Hz for card backdrops — `LiveFrameStore.backdropRefreshInterval`) so the backdrop still drifts
        // behind every pushed card without repainting a full-screen blur every camera frame. The camera is
        // instead torn down when the SCENE leaves `.active`
        // (the onChange below), so a genuine background/teardown still releases the camera and GPS — a navigation
        // push does not. `camera.start()`/`camera.stop()` are idempotent (guarded by `session.isRunning`).
        .onDisappear { model.stopLocationUpdates() }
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
                model.start(route: .scene)
                // AN4 A18: re-claim the MICROPHONE too, not just the camera. Backgrounding runs `model.stop()`
                // below, which drops the mic demand and hands the audio session back so the user's music resumes
                // — correct, and the whole point of that fix. But the RAISE on the way back in was never written:
                // `applyMicrophone` is reachable only from `onAppear` (which does not re-fire on a foreground
                // return, because the view never unmounted) and from a tap on the toggle. So the mic tile kept
                // reading ON from the persisted setting while the session sat at `.ambient`, and — exactly as
                // `CameraSession.setMicrophoneEnabled` warns — an input attached to a still-`.ambient` session
                // "connects happily and then never delivers a single buffer". Every recording made after an
                // app-switch was silent; the capture-side empty-audio check is what caught it on device.
                // `userInitiated: false` for the same reason `onAppear` uses it: returning to the foreground is
                // not a tap, and must never pop a microphone prompt nobody asked for.
                //
                // SUPERSEDED BY A19, DELIBERATELY KEPT FOR THIS BUILD. `CameraSession.start()` now restores the
                // whole audio posture — the demand AND the graph attach — on every open, which is the mechanism
                // this line was a single instance of. The `model.start(route:)` call directly above therefore
                // already does everything this line does, and this is a redundant duplicate (harmless: the raise
                // is idempotent per owner and the graph sync is a no-op when the input is already attached).
                // It stays because A18 is the only mechanism CONFIRMED to work on a real phone, and A19's
                // replacement is not confirmed yet. REMOVE IT once a device run shows the foreground return
                // still records sound with this line gone.
                model.applyMicrophone(enabled: settings.micEnabled, userInitiated: false, route: .scenePhase)
                Task { await model.refreshRoster() }
                // Freshness §8 moment 1: refresh the owed-approval counts on foreground so the button
                // badge is current when the user returns. Fail-soft (last-known on a failed fetch).
                Task { await actionableCounts.load() }
                // A72 (repaired) — AND PICK UP ANY CLIP iOS PARKED WHILE WE WERE AWAY. A render whose background
                // grace window ran out is set aside rather than failed, and this is the moment that stops being
                // true. It restores what backgrounding did before A72 — the render froze and carried on when the
                // photographer came back — with a state they could see in between.
                //
                // HERE, BESIDE THE OTHER FOREGROUND WORK, because this view stays mounted across a push to the
                // Light Table (that is the whole reason the camera lifecycle moved onto scenePhase), so it fires
                // whether the photographer comes back to the viewfinder or to the table. A no-op when nothing was
                // parked, so it costs a set check on every foreground and nothing else.
                model.resumeRendersPausedForBackground()
            } else {
                // Self-timer §8: background / leave active cancels countdown; armed delay stays.
                model.cancelSelfTimerCountdown()
                // Leaving the foreground (background / inactive): the camera is no longer the active
                // recognition surface. Tear the session down here (item 6) — this is the scene-driven stop that
                // replaced the disappear-driven one, so a navigation push keeps the camera live (and the card
                // backdrop with it) while a real background still releases the camera and GPS. The Light Table
                // open (RingNavShell) and the sign-in gate (`setSuspendedByAuthGate`) also stop it.
                // `model.stop()` also stops GPS sampling
                // immediately (spec §5.2). Returning to `.active` re-runs `start()` + `refreshRoster`, which
                // re-arms location when a Click is premises-gated.
                model.stop(route: .scene)
            }
        }
        // Apply a live flip of the mic toggle to the running camera's audio session immediately, so
        // turning the mic on/off takes effect without re-opening the camera (the onAppear above applies
        // the persisted state on open; this covers a flip while the camera is live).
        // `userInitiated: true`: this fires from a TAP on the mic toggle, so an undetermined microphone permission
        // is prompted for here and only here (workline AN4).
        // The one microphone trigger, in a hoisted modifier (see `MicrophonePostureModifier`) rather than
        // inline: `body` is at the SwiftUI type-checker ceiling, and keeping this out of the chain is free
        // headroom. It was inline until A40 hoisted a PAIR out here; Layer 2's capture-mode trigger is
        // reverted and the wrapper is kept, because putting the survivor back inline buys nothing and costs
        // type-check budget.
        .modifier(MicrophonePostureModifier(model: model, settings: settings))
        // Apply a live flip of the burst-suspend lever to the running camera (wave-suspend-detect), so an
        // A/B flip in Settings > Developer takes effect immediately without re-opening the camera.
        .onChange(of: settings.pauseDetectionDuringBurst) { _, newValue in
            model.setPauseDetectionDuringBurst(newValue)
        }
        // Dismiss the My Clicks hub whenever the Light Table review surface comes up, so the hub sheet
        // never sits over the review (the table vends its own chrome). Re-opening is a deliberate tap.
        .onChange(of: model.showReview) { _, isReviewing in
            if isReviewing {
                showHub = false
                // Self-timer §8: leaving the viewfinder cancels countdown; armed delay stays.
                model.cancelSelfTimerCountdown()
            }
        }
        // THE "CAPTURE FAILED" ALERT STAYS, and is deliberately not folded into the inline camera-state
        // message below the preview. It carries EVENTS, not states: a photo that didn't save ("Couldn't
        // take the photo - nothing was saved"), a recording that wouldn't start, a video that couldn't be
        // written. Each is a one-off about a specific attempt that has already passed, and each needs to
        // interrupt — a lost capture the user believes they took is the one thing on this surface worth
        // blocking for. An inline message would be the wrong shape: there is no ongoing condition to
        // describe, and the next frame would paint over it.
        //
        // The camera-permission path was REMOVED from this alert (it now renders inline in
        // `LivePreviewLayer`). What routed here was the OPPOSITE shape — a persistent condition, not an
        // event — so an alert could only ever be dismissed, after which nothing was left on screen. The
        // `.noInput` branch of `cameraSession(_:didFailInputWith:)` no longer writes `lastError` at all.
        //
        // THE TITLE IS NO LONGER A CONSTANT (workline AN4). Almost every message here is about a capture that did
        // not happen, and "Capture failed" is the right words for those — it stays the default and the model resets
        // to it on every write. The microphone messages are the exception: the loudest of them describes a clip that
        // saved perfectly and merely came out without sound, and titling that "Capture failed" would tell the
        // photographer they lost a video that is sitting in the pocket. See `ViewfinderModel.lastErrorTitle`.
        .onChange(of: model.lastError) { _, newValue in showError = (newValue != nil) }
        .alert(model.lastErrorTitle, isPresented: $showError) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
        // C24b — THE SURFACE STAMP, outermost so it covers every overlay this body hangs (the pill above all).
        // Chrome drawn here claims AS the camera, so it can never bind the Light Table loupe's window-level tap
        // observer even if it is somehow mounted while the table owns the glass — the belt to the mount's braces.
        // The in-place `LightTableView` overlay above re-stamps itself `.lightTable`, and the nearest stamp wins,
        // so the `-LoupeDiagnostic` path keeps working. See `ChromeTouchClaim`.
        .chromeTouchSurface(.camera)
    }
}

/// THE ONE THING THAT MOVES THE MICROPHONE: the photographer tapped the mic tile. `userInitiated: true` —
/// they just asked for the microphone, so an undetermined permission is prompted for here and only here
/// (workline AN4), and that prompt is the answer to their tap.
///
/// THERE WAS A SECOND TRIGGER HERE AND IT IS REVERTED (build 2368). A40 Layer 2 added
/// `.onChange(of: model.captureMode)`, re-applying the microphone on every capture-mode switch so that Photo
/// could hold the polite `.ambient` posture and leave the photographer's music playing. It wedged the camera:
/// the re-apply pushed `microphoneEnabled` false in Photo and true again on the switch to Video, which moved
/// `CameraSession`'s mic-input attach off the stopped session in `start()` and onto a RUNNING session at the
/// switch. On device the whole capture session then went silent — zero video AND zero audio sample buffers,
/// no `AVCaptureSessionRuntimeError`, dead until force-quit. The evidence is written up in
/// `CaptureModeRouting`, where the gate used to live.
///
/// DO NOT RE-ADD A CAPTURE-MODE TRIGGER HERE without separating the audio-session claim from the
/// capture-graph attach. It is the attach, not the posture, that cannot move.
///
/// A VIEWMODIFIER RATHER THAN AN INLINE `.onChange`: `ViewfinderView.body` is at the SwiftUI type-checker
/// ceiling. Hoisting was A40's doing and it is kept — putting the survivor back inline buys nothing.
private struct MicrophonePostureModifier: ViewModifier {
    @ObservedObject var model: ViewfinderModel
    @ObservedObject var settings: AppSettings

    func body(content: Content) -> some View {
        content
            .onChange(of: settings.micEnabled) { _, enabled in
                model.applyMicrophone(enabled: enabled, userInitiated: true, route: .toggle)
            }
    }
}

/// The VIDEO recording HUD (spec: "Recording HUD"): a distribution-cap COUNTDOWN beside a resolution badge.
/// It counts the cap's seconds down to `0:00`, then continues into NEGATIVE RED (`-0:03`, `-0:12`, …). The clip
/// is NEVER auto-stopped — the red only signals "past here it won't distribute in full". Both the countdown and
/// the badge read the single `StreamDistributionCap`, so a future bolt-on that lifts the cap moves both here.
/// Mounted only for Video, never Live (Live auto-stops with still-like chrome).
///
/// A38 — WHERE THIS SITS IS NOT THIS VIEW'S PRIVATE BUSINESS ANY MORE. The floating toolbar reserves the band
/// this occupies out of its own float area while a clip rolls in landscape, and it reads that band from
/// `RecordingHUDBand`. So the `.padding(.vertical, 6)` on the capsule below is load-bearing OUTSIDE this
/// struct: change it, or the font, and `RecordingHUDBand.capsuleHeight` has to move with it or the toolbar
/// will start clipping the countdown again.
private struct RecordingCapCountdownHUD: View {
    let startedAt: Date
    /// A37 — the phone was turned while recording. The line below is why nothing rotated.
    var rotationHeld: Bool = false
    private let cap = StreamDistributionCap.current

    var body: some View {
        VStack(spacing: 6) {
            countdown
            // SAY IT, rather than let a control quietly stop responding. A clip carries ONE orientation, fixed
            // at the shutter, so turning the phone mid-recording cannot change the clip — and chrome that turned
            // anyway would be promising something the recording never delivers. Transient: it answers the
            // question the user just asked by turning the phone.
            if rotationHeld {
                Text("Rotation is held while recording")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
                    .transition(.opacity)
                    .accessibilityLabel("Rotation is held while recording")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: rotationHeld)
    }

    private var countdown: some View {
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
