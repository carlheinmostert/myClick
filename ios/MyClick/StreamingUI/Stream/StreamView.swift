import SwiftUI
import AVFoundation

/// Receives exactly one already-opened Stream payload. Images keep the existing path; movies get an
/// in-place AVPlayerLayer with audio. A video is never shown as its poster or decoded through `UIImage`.
struct StreamProtectedMediaContent: View {
    @ObservedObject var model: StreamViewModel
    let id: BlobID
    let big: Bool
    /// When true, the card chrome (outside the play control) may open 1-Up; the play button always
    /// swallows its own tap (X13).
    var opensOneUpOnBackgroundTap: Bool = false
    var onOpenOneUp: (() -> Void)? = nil
    /// A LIVE Photo carries BOTH a still (its key photo, in `decryptedImages`) AND a paired movie (in
    /// `decryptedVideoURLs`). By default the still wins, so a Live reads as a flat photo. In ONE-UP we set this
    /// so a Live offers the SAME play affordance as a video — playing the paired movie (with audio on the
    /// explicit play tap) through `StreamProtectedVideoSurface` — instead of a motionless still. Left false
    /// everywhere the still is the right poster (the grid handles Live motion via its autoplay surface).
    var livePrefersMotion: Bool = false
    /// AF62 — whether a movie shown here starts PLAYING on mount instead of waiting for a tap. Threaded exactly like
    /// `livePrefersMotion` above, and set by the ONE-UP alone (`StreamPeekOverlay.photoLayer`). Default false keeps
    /// every other call site inert BY CONSTRUCTION — see `StreamProtectedVideoSurface.autoplays` for why that default
    /// is load-bearing rather than merely tidy.
    var autoplays: Bool = false

    var body: some View {
        Group {
            if livePrefersMotion, model.isLivePhotoBlob(id), let movieURL = model.decryptedVideoURL(id) {
                // LIVE in one-up — the same play/pause affordance a video gets (audio only on the explicit play).
                StreamProtectedVideoSurface(url: movieURL, big: big,
                                            opensOneUpOnBackgroundTap: opensOneUpOnBackgroundTap,
                                            onOpenOneUp: onOpenOneUp,
                                            autoplays: autoplays,
                                            hasAudio: model.videoHasAudioTrack(id))
            } else if let image = model.decryptedImage(id) {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let movieURL = model.decryptedVideoURL(id) {
                StreamProtectedVideoSurface(url: movieURL, big: big,
                                            opensOneUpOnBackgroundTap: opensOneUpOnBackgroundTap,
                                            onOpenOneUp: onOpenOneUp,
                                            autoplays: autoplays,
                                            hasAudio: model.videoHasAudioTrack(id))
            } else if model.bytesEncrypted {
                EncryptedScenePlaceholder(big: big, loading: model.displayDecrypting.contains(id),
                                          failed: model.displayDecryptDidFail(id),
                                          retiredWorld: model.displayIsRetiredWorld(id),
                                          onRetry: { model.retryDisplayDecrypt(id) })
            }
        }
    }
}

/// Local-only video playback for an already recipient-masked, protected temporary movie.
///
/// PLAYBACK IS FRAMEWORK-FIRST — `LoopingMoviePlayer` (`AVQueuePlayer` + `AVPlayerLooper`), the SAME idiom the grid's
/// `StreamAutoplayController` presses, rather than a second hand-rolled end-observer. Looping is not decoration here:
/// a plain `AVPlayer` parked at its item end makes the next `play()` a NO-OP, so the transport glyph read "pause"
/// forever and did nothing until the surface was dismissed and re-opened. A looper never reaches an item end, so the
/// control can never die.
struct StreamProtectedVideoSurface: View {
    let url: URL
    let big: Bool
    var opensOneUpOnBackgroundTap: Bool = false
    var onOpenOneUp: (() -> Void)? = nil
    /// AF62 — whether this surface starts PLAYING the moment it mounts. Set by the ONE-UP alone
    /// (`StreamPeekOverlay.photoLayer`): opening a clip — often one already looping in the grid you opened it from —
    /// must not stop it dead.
    ///
    /// The default MUST stay false, and not merely for tidiness: `StreamPeekOverlay.fivePhotoWheel` mounts four
    /// sidecar cards through `adjacentCard` → `StreamProtectedMediaContent`, a plain video has no stills entry so it
    /// falls through to THIS surface, and `warmWheelNeighbours()` has already decrypted their URLs. An unconditional
    /// mount-time `play()` would therefore run five clips at once, four of them behind `.allowsHitTesting(false)`
    /// with no way to stop them. Default-false is what makes every non-one-up call site silent by construction.
    ///
    /// Autoplay mounts SILENT and is then brought in line with the remembered preference (A79) — see
    /// `applyRememberedSound`. A clip whose sound the user last turned on plays with sound when it opens.
    var autoplays: Bool = false
    /// Whether this clip carries an audio track — `nil` while the model's asset probe is still in flight
    /// (`StreamViewModel.videoHasAudio`). AN4 Part 2's third state: before it, this surface offered to unmute
    /// clips that contain no sound at all, which is an unmute that does nothing with nothing to explain it.
    var hasAudio: Bool? = nil

    /// THE SOUND CHOICE, REMEMBERED FOR THE RUN OF THE APP AND SHARED WITH THE LIGHT TABLE (A79).
    ///
    /// This was `@State private var muted = true`, reset on `.onDisappear`, so every Stream clip opened quiet
    /// while the film strip remembered — one control, two behaviours, depending on which surface you were
    /// standing on. Carl reversed AN4 decision 5 to end that. It is the SAME object `LightTableSession
    /// .playbackSoundOn` opens onto; see `PlaybackSoundPreference` for the lifetime, for why it is not
    /// persisted, and for the consequence that was chosen along with it.
    ///
    /// Injectable (defaulting to the app-wide instance) so a test can pin what this surface opens with without
    /// leaking an unmute into the next case.
    @ObservedObject var soundPreference: PlaybackSoundPreference

    @State private var loop: LoopingMoviePlayer?
    @State private var playing = false
    /// This surface's stable identity in `AppAudioSession`'s demand set. The five-photo wheel mounts several of
    /// these at once, and object identity is what stops one dismissal from dropping another's sound demand.
    @State private var soundOwner = PlaybackSoundOwnerToken()

    /// SPELLED OUT rather than left to the synthesised memberwise initialiser, which the three `private` `@State`
    /// properties above make `private` too — so nothing outside this file, tests included, could build one. The
    /// defaults are exactly the ones the property declarations carried; the only new parameter is the sound
    /// preference, so that a test can hand this surface a fresh one (A79).
    init(url: URL,
         big: Bool,
         opensOneUpOnBackgroundTap: Bool = false,
         onOpenOneUp: (() -> Void)? = nil,
         autoplays: Bool = false,
         hasAudio: Bool? = nil,
         soundPreference: PlaybackSoundPreference = .shared) {
        self.url = url
        self.big = big
        self.opensOneUpOnBackgroundTap = opensOneUpOnBackgroundTap
        self.onOpenOneUp = onOpenOneUp
        self.autoplays = autoplays
        self.hasAudio = hasAudio
        _soundPreference = ObservedObject(wrappedValue: soundPreference)
    }

    /// What the sound control says about THIS clip — the SAME expression the Light Table's three rows evaluate,
    /// over the SAME two inputs, so the two surfaces cannot answer differently about one clip. Exposed rather
    /// than inlined into `controls` so the parity is testable on the value type itself.
    ///
    /// The Stream does not need the `probeBelongsToThisClip` overload the film strip uses. `hasAudio` is handed
    /// in per blob id by `StreamProtectedMediaContent` from `StreamViewModel.videoHasAudio`, and the one-up is
    /// `.id(liveID)`-reminted per clip, so this surface can never be holding another clip's answer.
    var soundState: PlaybackSoundState {
        PlaybackSoundState.resolve(hasAudio: hasAudio, userWantsSound: soundPreference.soundOn)
    }

    var body: some View {
        ZStack {
            Color.black
                .contentShape(Rectangle())
                .onTapGesture {
                    // X13: tap on card around play opens 1-Up; play button swallows its own tap below.
                    guard opensOneUpOnBackgroundTap else { return }
                    onOpenOneUp?()
                }
            // Mounted PERMANENTLY with an OPTIONAL player — never a late `if let player { … }` branch, which did not
            // realize on device (#591/#592; see `EmbeddedRenderMovieLayer`). A nil-player layer draws nothing, so the
            // black backing shows through until `onAppear` builds the loop and `updateUIView` swaps it in. That
            // matters more now than it did: an autoplaying surface has no tap to rescue a layer that never realized.
            EmbeddedRenderMovieLayer(player: loop?.player, videoGravity: .resizeAspectFill)
                .allowsHitTesting(false)
            controls
        }
        .onAppear {
            guard loop == nil else { return }
            let loop = LoopingMoviePlayer(url: url)   // muted + gap-free looping by construction
            self.loop = loop
            guard autoplays else { return }
            loop.play()
            playing = true
            applyRememberedSound(to: loop)
        }
        // A79 — the probe usually lands AFTER the mount, and `applyRememberedSound` refuses to unmute a clip it
        // cannot yet confirm has audio. Without this, a remembered unmute would silently lapse on exactly the
        // clips where the decrypt is slow — the ones most likely to have a soundtrack worth hearing.
        .onChange(of: hasAudio) { _, _ in
            guard let loop else { return }
            applyRememberedSound(to: loop)
        }
        .onDisappear {
            loop?.teardown()
            loop = nil
            playing = false
            // Hand the audio channel back with the surface (AN4 Part 2). A dismissed clip that still held a
            // `.playback` demand would keep other apps' audio interrupted with nothing playing. The user's
            // CHOICE is not reset with it any more (A79) — that is the whole change: the channel is per
            // surface, the answer to "may this make noise at me" is app-wide.
            AppAudioSession.shared.drop(.playback, owner: soundOwner)
        }
    }

    /// The transport + sound controls. On an AUTOPLAYING surface "play" is meaningless — it already is — so SOUND
    /// leads, with the transport beside it. They are kept as two controls because they are two orthogonal states:
    /// folding them into one glyph always loses a transition, and re-muting a looping clip without pausing it is
    /// a real one. A non-autoplaying surface keeps the single play/pause control it has always had.
    ///
    /// THE SOUND GLYPH IS ON THE AUTOPLAYING SURFACE ONLY, and that is not a gap now that the choice is
    /// remembered (A79). The only non-autoplaying mounts of this surface are the peek wheel's four sidecars,
    /// which sit behind `.allowsHitTesting(false)` and are never played, so there is no reachable surface that
    /// can sound without a control to silence it.
    ///
    /// AN4 Part 2 — the sound glyph resolves through `PlaybackSoundState`, the SAME pure state machine the
    /// Light Table's three rows use, over the same remembered preference, so a clip reads identically wherever
    /// it is opened.
    private var controls: some View {
        HStack(spacing: big ? 14 : 8) {
            if autoplays {
                let state = soundState
                glyphButton(state.glyphName, label: state.accessibilityLabel,
                            enabled: state.isInteractive,
                            opacity: state.glyphOpacity) { loop in
                    setSoundOn(!soundPreference.soundOn, on: loop)
                }
            }
            glyphButton(playing ? "pause.fill" : "play.fill",
                        label: playing ? "Pause video" : "Play video") { loop in
                if playing { loop.pause() } else { loop.play() }
                playing.toggle()
                // A79 — a clip started by hand honours the remembered choice too, exactly as the autoplaying
                // one does. `applyRememberedSound` reads `playing`, which the toggle above has just settled.
                applyRememberedSound(to: loop)
            }
        }
    }

    /// Answer the sound question for EVERY surface, then make this player obey it. The preference moves first
    /// because it is the shared answer; the player follows.
    ///
    /// ORDER INSIDE THE PLAYER STEP IS LOAD-BEARING and matches the Light Table's
    /// `EmbeddedRenderMovieController.setSoundOn`: raise or drop the audio-session demand, THEN touch the
    /// player. `.ambient` (the polite default) is silenced by the hardware silent switch, so unmuting the player
    /// before the category changed would produce a clip that is unmuted and inaudible on a silenced phone
    /// (AN4 decision 3).
    private func setSoundOn(_ on: Bool, on loop: LoopingMoviePlayer) {
        soundPreference.soundOn = on
        applyToPlayer(on, loop: loop)
    }

    /// Bring a freshly-built player in line with the remembered preference (A79) — the Stream's counterpart to
    /// the film strip's `stripVideoSurface.setSoundOn(session.playbackSoundOn)` after every load. A
    /// `LoopingMoviePlayer` is muted by construction, so without this a remembered unmute would lapse silently
    /// on every clip and the glyph would say "on" over a silent player.
    ///
    /// TWO GUARDS, both of them the difference between this and a naive unmute:
    ///
    /// - **Only a PLAYING surface.** The peek wheel mounts four silent sidecars behind the front card. Four
    ///   `.playback` demands raised for four players that are not running would interrupt other apps' audio for
    ///   nothing, and there is no control on a sidecar to take it back.
    /// - **Only a clip we KNOW has audio.** `hasAudio == nil` is the probe still in flight; the control itself
    ///   is inert in that state (`PlaybackSoundState.unknown`), and raising a demand behind an inert control
    ///   would be the same fake-transport lie in the other direction. `.onChange(of: hasAudio)` re-runs this the
    ///   moment the probe answers.
    private func applyRememberedSound(to loop: LoopingMoviePlayer) {
        guard playing, hasAudio == true else { return }
        applyToPlayer(soundPreference.soundOn, loop: loop)
    }

    /// The player half of `setSoundOn`, split out so `applyRememberedSound` can obey the preference without
    /// writing it back to itself.
    private func applyToPlayer(_ on: Bool, loop: LoopingMoviePlayer) {
        if on {
            AppAudioSession.shared.raise(.playback, owner: soundOwner)
            loop.isMuted = false
        } else {
            loop.isMuted = true
            AppAudioSession.shared.drop(.playback, owner: soundOwner)
        }
    }

    /// One circular glyph control, styled exactly as this surface's long-standing play button.
    private func glyphButton(_ systemName: String, label: String,
                             enabled: Bool = true,
                             opacity: Double = 1,
                             action: @escaping (LoopingMoviePlayer) -> Void) -> some View {
        Button {
            guard let loop else { return }
            action(loop)
        } label: {
            Image(systemName: systemName)
                .font(.system(size: big ? 22 : 13, weight: .bold))
                .foregroundStyle(.white.opacity(opacity))
                .padding(big ? 12 : 7)
                .background(.black.opacity(0.55), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

// MARK: - StreamView — the STREAM (receive) production surface
//
// A vertical scrolling feed of the actual photos, newest at top. A LEFT-EDGE timeline-spine coverage
// heatmap (bright = unseen, cools as photos dwell) + a draggable scrubber. PINCH zooms out through a
// time-bucket ladder (feed → 5-min → 30-min → day) and pinch-in to the feed/single photo. The floating
// Action toolbar offers Download + outbound-only Retract (two-tap arm-confirm). Inbound|Outbound toggle
// + per-Click filter pills. New arrivals are anchor-preserving (the viewport never jumps).
//
// No business logic here — `StreamViewModel` owns it all. Renders in both orientations: the spine + feed
// sit side by side; a wide layout just gives the feed more width.

struct StreamView: View {
    // The model is OWNED EXTERNALLY and injected (Task A — model hoist). The ring's `RingNavShell` holds
    // a single long-lived `StreamViewModel` in a `@StateObject` holder so leaving + returning to the
    // Stream reuses the SAME model (its filters AND its in-memory decrypt cache persist; no re-list /
    // re-decrypt on return). The heavy VIEW still mounts/unmounts with the surface (a co-mounted Stream
    // collapses the live camera — see RingNavShell). The dev rig path injects its model via
    // `StreamViewHosting`, which owns the `@StateObject` for that (rig-only) lifetime.
    @ObservedObject var model: StreamViewModel
    let onBack: () -> Void
    /// K36b — the pill's LEADING SYSTEM CONTROLS (myClick + Settings), threaded through so they ride the Stream's
    /// FloatingToolPill too (K36 wired only the viewfinder pill). The host (`RingNavShell`'s Stream panel) builds it
    /// the SAME way `viewfinderSystemControls` does — the contributing-Clicks count, the K14 offline `wifi.slash` +
    /// tap-to-reconnect, the owed-approvals badge, opening the Clicks hub, and opening Settings — since all that
    /// state lives on the viewfinder model + app-wide connectivity, not on the Stream. nil for the dev rig
    /// (`StreamViewHosting`) which has no viewfinder model in scope; the bar then renders exactly as before.
    let systemControls: PillSystemControls?

    @EnvironmentObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase

    /// Whether the peek/focus popup's "Matrix" backdrop should animate. Driven by the Stream's on-screen +
    /// scene-active lifecycle (`setStreamOnScreen` / `scenePhase`) so the rain pauses the instant the Stream
    /// leaves the screen or the app backgrounds, and threaded into `StreamPeekOverlay.active`. (The always-on
    /// grid-feed backdrop was removed; only the peek popup keeps the rain — AF3.)
    @State private var backdropActive = false

    /// The scrubber position (0 = Now/top, 1 = oldest/bottom). The Spine's drag WRITES it; the feed's
    /// `ScrollViewReader` READS it to `scrollTo` (the dead-wire fix, ADR-0022 §2.5). The feed-driven
    /// auto-track also writes it — but ONLY while not dragging (the guard below).
    @State private var scrollFraction: CGFloat = 0

    /// The viewport-proportional thumb height as a fraction of the track (ADR-0022 §2.5): `viewport /
    /// content`. Computed from the feed's content height vs its visible height; 1.0 when everything fits.
    @State private var thumbHeightFraction: CGFloat = 1

    /// The drag-vs-auto-track guard (ADR-0022 §2.5). True while the finger is down on the Spine thumb. While
    /// true the feed's scroll-offset preference must NOT write `scrollFraction` (the drag owns it); while
    /// false a programmatic `scrollTo` from a drag must NOT be re-triggered by the resulting offset change.
    @State private var isDraggingThumb = false

    /// The feed's measured content + viewport heights, for the viewport-proportional thumb. Updated from the
    /// scroll-offset reader.
    @State private var feedViewportHeight: CGFloat = 0
    @State private var feedContentHeight: CGFloat = 0

    /// The previous `MagnificationGesture` cumulative value (Item 6). The gesture reports a value cumulative
    /// from its start (1.0 at touch-down); we derive the incremental pinch factor as `value / lastMagnification`
    /// and feed THAT to the model so the continuous scale tracks the finger. Reset to 1 on gesture end.
    @State private var lastMagnification: CGFloat = 1

    /// THE GUARDED GATE (the Feed↔Focus detent). Which world the CURRENT Stream pinch gesture started in,
    /// sampled ONCE on the first `.onChanged` tick and held for the gesture's life (reset to nil on end). A
    /// gesture that began UP in browse is confined — a spread clamps at the Feed floor and cannot enter Focus;
    /// only a gesture that began ON the floor crosses. See `FocusHandoff.entryStartZone`.
    @State private var pinchStartZone: FocusHandoff.GestureStartZone?

    /// Latches that this gesture has already fired the heavy boundary haptic at the clamp, so a confined spread
    /// held against the Feed floor buzzes ONCE, not every tick. Reset on gesture end.
    @State private var firedBoundaryHaptic = false

    /// FOCUS MODE — the full-screen single-photo viewer that floats OVER the Stream. Non-nil ⇒ open, on that
    /// photo. You fall into it by DOUBLE-TAPPING a feed photo, or by continuing to SPREAD once the Stream's
    /// pinch has already collapsed to the Feed floor (the continuous handoff: buckets → Feed → into the photo).
    /// The overlay owns its own pinch/pan/browse gestures (it sits above the ScrollView, so it is not starved).
    /// UNIFIED 1-UP VIEWER (item 4 + 2026-07-05 Stream UX) — the photo currently popped over the hazy grid, or
    /// nil. A single tap (SELECT off), double-tap, or a pinch-at-feed-floor raises it at feed-scale; pinch
    /// continues zooming on the SAME surface (no peek→Focus handoff). Tap-outside dismisses at any zoom; pinch-in
    /// past feed-scale is the secondary exit. The model holds the authoritative `peekedID` (exclusive ViewTime);
    /// this `@State` mirror lets the overlay animate in/out.
    @State private var peekedID: BlobID?

    // MARK: - Paint multi-select (the Apple-Photos drag-to-select sweep)
    //
    // ONLY active while SELECT mode is on. A one-finger drag that BEGINS on a photo paints selection across every
    // cell it crosses (the start cell sets the polarity — see `StreamViewModel.paintMode`). It composes with the
    // two-finger pinch as a `.simultaneousGesture` so the column-density ramp is never starved, and it self-drives
    // the feed scroll while the finger sits in the top/bottom edge zone so the whole set stays reachable in one
    // sweep. In peek/normal mode this gesture is inert (it only paints when `model.selectMode`), so the existing
    // scroll / peek-swipe behaviour is unchanged.

    /// Live map of every rendered grid/feed cell's frame in the `.global` coordinate space, collected via
    /// `CellFrameKey`. The paint drag hit-tests the finger location (also read in `.global`) against THIS to find
    /// the cell under the finger on each tick. Empty until the first layout pass; a missing cell (off-screen /
    /// mid-scroll) simply isn't hit.
    @State private var cellFrames: [BlobID: CGRect] = [:]

    /// The polarity of the IN-PROGRESS paint sweep, sampled ONCE from the cell the drag began on (nil ⇒ no sweep
    /// armed yet this gesture). Held for the gesture's life so the whole sweep adds-or-removes consistently.
    @State private var paintMode: StreamViewModel.PaintMode?

    /// The last cell the paint sweep applied to — so we don't re-apply (and re-haptic) the same cell on every tick
    /// while the finger dwells inside one thumb. Reset on gesture end.
    @State private var lastPaintedID: BlobID?

    /// The last finger location (in `.global` space) the paint sweep saw — held so the edge auto-scroll can RE-PAINT
    /// under a STATIONARY finger. While the finger parks in an edge band the feed scrolls but the gesture's
    /// `.onChanged` never re-fires (the finger isn't moving), so without this the rows that slide under the parked
    /// finger would be skipped. After each auto-scroll tick relays the cells we re-hit-test at THIS location and
    /// paint the newly-arrived cell. Nil ⇒ no sweep finger down this gesture.
    @State private var lastPaintLocation: CGPoint?

    /// PAINT-OWNS-THE-SCROLL-WIRE flag — held true for the LIFE of a paint sweep so the DRAG → FEED `scrollFraction`
    /// wire stays open (the edge auto-scroll can move the feed) and the FEED → THUMB auto-track stands down (no echo
    /// fight). DELIBERATELY SEPARATE from `isDraggingThumb`: that flag is the thumb-scrub signal the spine overlay
    /// observes to REVEAL/expand itself + pin open + suppress its idle-hide. Routing the paint wire through its OWN
    /// flag keeps a paint sweep from spuriously revealing the spine, while still holding the scroll wire open. The
    /// DRAG → FEED + auto-track guards accept EITHER flag; only the spine-reveal / idle-hide read `isDraggingThumb`.
    @State private var isPaintScrolling = false

    /// The repeating auto-scroll driver, live only while the painting finger is parked in an edge zone. Each tick
    /// nudges `scrollFraction` (with `isPaintScrolling` held true so the existing DRAG → FEED wire scrolls the
    /// feed) toward the top/bottom so the sweep can run past a screenful. Nil when the finger is in the dead zone.
    @State private var autoScrollTimer: Timer?
    /// The signed auto-scroll velocity the live timer is applying (>0 scrolls toward the OLDEST/bottom, <0 toward
    /// NEWEST/top), as a `scrollFraction` delta per tick. 0 ⇒ no auto-scroll this frame.
    @State private var autoScrollVelocity: CGFloat = 0
    /// The feed viewport's height (points), so the edge-zone test (and the auto-scroll ramp) know where the
    /// top/bottom bands are. Seeded from the measured viewport height.
    @State private var paintViewportHeight: CGFloat = 0
    /// The feed viewport's GLOBAL top (minY), so a finger location read in `.global` space can be converted to a
    /// feed-local Y (`fingerY - originY`) for the edge-zone test. The paint gesture + cell frames both read
    /// `.global`, so the band test must subtract this origin.
    @State private var paintViewportOriginY: CGFloat = 0

    /// DEVICE-FEEL TUNABLES (paint multi-select) — exposed as named constants so Carl can tune the sweep on glass.
    enum PaintTuning {
        /// The drag distance (points) before the paint gesture engages. Deliberately TINY so the sweep feels
        /// instant — it must beat the feed's scroll for ownership the moment the finger moves in select mode.
        static let minimumDistance: CGFloat = 2
        /// Shrinks each cell's hit rect inwards (points) before the finger-location test, so a finger grazing the
        /// gap between two thumbs doesn't paint both. 0 ⇒ the full cell frame is the hit target.
        static let hitTestInset: CGFloat = 3
        /// The height (points) of the auto-scroll bands at the TOP and BOTTOM of the viewport. While the painting
        /// finger sits inside a band the feed auto-scrolls so the sweep continues past a screenful.
        static let edgeZoneHeight: CGFloat = 90
        /// The auto-scroll tick interval (seconds) — the repeating timer's period. ~60 fps.
        static let autoScrollTick: TimeInterval = 1.0 / 60.0
        /// The MAX auto-scroll speed as a `scrollFraction` delta per SECOND, reached at the very edge of the
        /// viewport. The per-tick delta is this × `autoScrollTick`, ramped by how deep into the band the finger is.
        static let autoScrollMaxFractionPerSecond: CGFloat = 0.55
        /// The ramp curve exponent for the edge-zone depth → speed mapping. 1 = linear; >1 eases in (gentle near
        /// the band's inner edge, fast at the very edge) so a finger resting just inside the band crawls.
        static let autoScrollRampExponent: CGFloat = 1.6
    }

    // MARK: - Sliver ⇄ expanding spine overlay (Item 4 + 4-refine)
    //
    // The spine is no longer a fixed HStack column — the feed is FULL-WIDTH and the spine renders as a
    // translucent frosted OVERLAY pinned to the feed's leading edge. It is ALWAYS present in one of two visual
    // states (4-refine — no longer ever fully gone):
    //   - COLLAPSED SLIVER (default): a slim ~`sliverWidth` strip showing a faint COMPRESSED heatmap + a
    //     position tick. Photos stay full-width; the sliver barely occludes.
    //   - EXPANDED full ~spineWidth spine: the grabbable thumb, full-size heatmap, day ticks, tap-to-jump track.
    // It EXPANDS on scroll / a left-edge touch, then COLLAPSES back to the sliver after `idleHideDelay` idle.
    // The width + opacity animate between the two. Throughout,
    // the scrub-to-scroll, the feed→thumb auto-track, the heatmap, and the dev double-tap reset stay reachable
    // when expanded.

    /// Whether the spine is EXPANDED (full spine) vs the collapsed sliver. Default false ⇒ the always-visible
    /// sliver. Expanded by a scroll or a left-edge touch; collapsed back after `idleHideDelay`.
    @State private var spineExpanded = false

    /// The current idle-collapse work item. Cancelled + replaced on every reveal signal so the countdown
    /// restarts; cancelled outright (not replaced) while the thumb is being dragged so the spine never collapses
    /// from under an active scrub.
    @State private var hideWorkItem: DispatchWorkItem?

    /// TAP-TO-JUMP plumbing (Item 6). A tap on the EXPANDED spine's cold track bumps `jumpToken` and stores the
    /// tapped `jumpFraction`; the feed's `ScrollViewReader` watches `jumpToken` and animates `scrollFeed(to:)`.
    /// A token (not the fraction alone) so two taps at the SAME fraction still each fire a jump.
    @State private var jumpToken = 0
    @State private var jumpFraction: CGFloat = 0

    /// Seconds of idle (no scroll, no spine interaction) after which the spine collapses back to the sliver.
    private static let idleHideDelay: TimeInterval = 1.5
    /// The collapsed-sliver width — a slim always-visible strip (4-refine).
    private static let sliverWidth: CGFloat = 5
    /// The width of the thin, leading-edge affordance that EXPANDS the spine on a tap or a swipe-right while it
    /// is the collapsed sliver. Deliberately narrow so it never blocks the photos' normal vertical scroll or
    /// taps. Covers the sliver, so a tap on the sliver expands it (reveal-then-jump — Item 6).
    private static let edgeRevealWidth: CGFloat = 18
    /// The feed content's horizontal padding (each side). Centralised because the RENDERED grid and the SPINE's
    /// pre-measure estimate must inset identically or the spine drifts from the blocks: the CV grid
    /// (`StreamGridView` / `StreamGridLayout`) lays its cells inside this inset, and the spine's column estimate
    /// (`spineMarkWeights(feedWidth:)`) reads the same full content width. It also pads the eager branch's
    /// gate/empty screens.
    static let contentHPadding: CGFloat = 10

    init(model: StreamViewModel,
         onBack: @escaping () -> Void,
         systemControls: PillSystemControls? = nil) {
        self.model = model
        self.onBack = onBack
        self.systemControls = systemControls
    }

    var body: some View {
        GeometryReader { root in
            // FULL-WIDTH FEED (Item 4) — the spine is no longer a fixed HStack column that steals width; the
            // feed now uses the WHOLE surface width and the spine renders as a transient frosted overlay on top
            // of its leading edge. So the GRID content width is the full surface width minus the feed's own
            // horizontal padding — the TRUE width the CV grid (`StreamGridView`) lays its cells inside, since
            // `StreamGridLayout` insets by the SAME `contentHPadding`. The spine's pre-measure column estimate
            // (`spineMarkWeights(feedWidth:)`) reads this SAME full content width, so the spine marks and the
            // rows they map to agree 1:1 on column count → row count → height. (Before the overlay change this
            // subtracted `spineWidth`; dropping that subtraction is the single feed-width source update the
            // full-width feed needs — keep the two reads identical or the marks mis-size.)
            let gridContentWidth = max(0, root.size.width - Self.contentHPadding * 2)
            // X21 — strip Island clearance. Prefer the root reader's safeTop; floor via
            // `StreamScrubBucketStripLayout` when a nested/ignored-safe-area surface under-reports (same
            // provenance / laser-beam discipline).
            let scrubStripTopInset = StreamScrubBucketStripLayout.topInset(
                safeTop: root.safeAreaInsets.top, screenHeight: root.size.height)
            // The Stream content ZStack and the floating-pill overlay are factored into sub-views so this `body`
            // stays a SHORT modifier chain — the prior single mega-expression here tripped SourceKit's "unable
            // to type-check this expression in reasonable time" (the Item-4 overlays + onAppear growth pushed it
            // over). Smaller, separately-typed sub-views keep the build fast and robust.
            streamContent(gridContentWidth: gridContentWidth, scrubStripTopInset: scrubStripTopInset)
            // K37b (device retest #2) — COLD-START LOADING INDICATOR, hoisted to a BODY-LEVEL overlay so it is
            // GUARANTEED above the `UICollectionView` grid (a sibling inside `streamContent`'s ZStack, which the
            // grid's own opaque-ish tiles could otherwise sit over) and is in the tree from the first frame the
            // Stream mounts — not deferred behind the grid. Covers the whole "grid would otherwise be BLACK"
            // window: from before `load()` returns entries, through the first tiles decrypting-and-painting.
            // `showsInitialLoading` drops once the FIRST photo paints (or the path is genuinely-empty / mock), so
            // it never spins forever. A near-opaque ground under the spinner so the black grid can't bleed through.
            .overlay {
                if model.showsInitialLoading { coldStartLoadingOverlay }
            }
            // UNIFIED 1-UP overlay (item 4 + 2026-07-05) — feed-scale photo over a frosted grid with continuous
            // pinch zoom, browse-at-fit, pan-when-zoomed, and tap-out dismiss. Below the pill so it stays reachable.
            .overlay { peekOverlay(topInset: scrubStripTopInset) }
            .overlay { pillOverlay }
            .overlay(alignment: .topTrailing) {
                if settings.showStreamBeansDiagnostic {
                    StreamBeansDiagnosticBadge(
                        model: model,
                        localSpineExpanded: spineExpanded,
                        localPeek: peekedID != nil,
                        localFocus: false,
                        useGridFeed: useGridFeed
                    )
                }
            }
            .animation(.easeInOut(duration: 0.2), value: model.status)
            // CONTINUOUS ZOOM (Item 6) — the pinch drives the continuous scale the WHOLE gesture, not just at
            // discrete >1.25/<0.8 thresholds. `MagnificationGesture.value` is cumulative from the gesture's
            // start (1.0 at touch-down), so we feed the model the INCREMENTAL factor since the last update
            // (`value / lastMagnification`); the model maps it onto the scale and auto-selects the ladder rung.
            // On lift-off the scale settles onto the nearest friendly rung (a gentle animated snap) so the feed
            // never rests between two units. Smooth, not jumpy.
            //
            // SIMULTANEOUS (pinch starvation fix) — attach the two-finger pinch as a `.simultaneousGesture` rather
            // than a plain `.gesture`. A plain `.gesture` is the lowest-priority modifier, so the feed's inner
            // `ScrollView` wins gesture arbitration and STARVES the pinch — `applyPinch` never fires. As a
            // simultaneous gesture the two-finger pinch runs ALONGSIDE the one-finger scroll instead of losing to
            // it, so zoom and scroll coexist. Spine-thumb drag and pull-to-refresh are unaffected.
            //
            // FOCUS HANDOFF (focus mode): once the scale has collapsed to the Feed FLOOR, a further SPREAD does
            // not just sit at the floor — it can fall INTO the photo. But the seam is GUARDED (founder choice
            // (a)): a single continuous pinch can NOT cross it. A spread that REACHES the floor while the gesture
            // STARTED up-stream clamps at the floor (with a heavy boundary haptic, once); only a NEW pinch that
            // began ON the floor crosses into Focus. The zone the gesture started in is sampled once on the first
            // tick (`pinchStartZone`) and held for the gesture's life. The routing is the pure
            // `FocusHandoff.streamPinch`.
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        let factor = lastMagnification > 0 ? value / lastMagnification : 1
                        lastMagnification = value
                        // GRID PATH — the `UICollectionView` grid owns the pinch via its OWN
                        // `UIPinchGestureRecognizer`; this SwiftUI gesture must NOT also drive the model or the two
                        // double-apply the zoom. Bail the instant the grid is the surface. In practice that is
                        // ALWAYS whenever there are photos to pinch: `useGridFeed` is false only in the three empty
                        // states, so the pinch path below this line is effectively dead — it survives because the
                        // gesture is attached above the branch, not because any user reaches it.
                        guard !useGridFeed else { return }
                        // PEEKING? The unified 1-up overlay owns the pinch — continuous zoom on the photo. Without
                        // this bail-out the same two-finger spread double-dispatches: this outer gesture would
                        // either mutate the hazy grid's `zoomScale` hidden BEHIND the overlay (violating the
                        // "exit preserves zoom" contract) or race the overlay's own pinch handler.
                        guard peekedID == nil else { return }
                        // Sample the start zone ONCE, on the first tick — held for the gesture's life so the
                        // gesture can't grant itself crossing permission mid-flight.
                        let zone = pinchStartZone ?? {
                            let z = FocusHandoff.entryStartZone(isAtFeedFloor: isAtFeedFloor)
                            pinchStartZone = z
                            return z
                        }()
                        // SELECT MODE never enters Focus (locked UX: select mode keeps the grid pinch zoom-RAMP but
                        // never crosses into Focus). When select is on, force the gesture down the `.stream` arm so
                        // the continuous column-density ramp still works (Carl confirmed: keep the ramp), but the
                        // Feed↔Focus handoff is suppressed — a spread just clamps at the Feed floor.
                        let routed: FocusHandoff.StreamPinchOutcome = model.selectMode
                            ? .stream
                            : FocusHandoff.streamPinch(factor: factor, isAtFeedFloor: isAtFeedFloor, startZone: zone)
                        switch routed {
                        case .enterFocus:
                            Haptics.boundaryGate()   // the gate CROSSING — heavy, distinct from the rung tick
                            enterPeekFromFeedFloor()
                        case .clampAtFeedFloor:
                            // Hard stop: confined to browse, hold at the floor. Buzz the boundary ONCE.
                            if !firedBoundaryHaptic {
                                firedBoundaryHaptic = true
                                Haptics.boundaryGate()
                            }
                            // Do NOT drive the model past the floor — it already clamps to minScale, so simply
                            // not entering Focus IS the clamp.
                        case .stream:
                            model.applyPinch(factor: factor)
                        }
                    }
                    .onEnded { _ in
                        lastMagnification = 1
                        pinchStartZone = nil
                        firedBoundaryHaptic = false
                        // GRID PATH (Slice 1) — the grid's own recognizer settles its zoom on lift-off; this
                        // SwiftUI gesture must not also settle (it never drove the model when the grid was up).
                        guard !useGridFeed else { return }
                        // Only settle the feed's zoom when this outer gesture actually drove it — never while the
                        // 1-up overlay owns the pinch (settling here would snap the hazy grid's rung behind a live
                        // peek, the same "exit preserves zoom" violation the onChanged guard prevents).
                        if peekedID == nil { model.settleZoomToNearestRung() }
                    }
            )
            // PAINT MULTI-SELECT (the Apple-Photos drag-to-select sweep) — a one-finger drag across the grid in
            // SELECT mode paints selection onto every cell it crosses. Attached as a SECOND `.simultaneousGesture`
            // so it runs ALONGSIDE the two-finger pinch (the column-density ramp is never starved) and alongside
            // the feed's own scroll. A tiny `minimumDistance` makes it engage the instant the finger moves. The
            // whole gesture is INERT unless `model.selectMode` — in peek/normal mode the body just bails on the
            // first tick, so the existing scroll / peek-swipe behaviour is untouched. The frame map it hit-tests
            // against is collected by `CellFrameKey` in the `.global` space (the same space the location reads).
            .simultaneousGesture(
                DragGesture(minimumDistance: PaintTuning.minimumDistance, coordinateSpace: .global)
                    .onChanged { value in handlePaintDrag(at: value.location) }
                    .onEnded { _ in endPaintDrag() }
            )
            // CELL FRAMES → the paint hit-test map. Every rendered grid/feed cell reports its frame in the
            // `.global` space via `CellFrameKey`; we fold the array of (id, rect) pairs into the lookup the
            // paint sweep tests the finger location against. Cheap — it only re-fires when a cell's frame moves
            // (a scroll or a zoom-rung relayout), and the reduce keeps the LAST frame reported for each id.
            .onPreferenceChange(CellFrameKey.self) { pairs in
                var map: [BlobID: CGRect] = [:]
                map.reserveCapacity(pairs.count)
                for pair in pairs { map[pair.id] = pair.rect }
                cellFrames = map
                // EDGE AUTO-SCROLL REACHABILITY: the cells just relaid out (a scroll moved them). If a paint sweep
                // is armed with the finger parked in an edge band, re-hit-test the parked finger against the new
                // frames so the row that slid under it gets painted — without this, parking at the edge selects
                // nothing (the gesture's `.onChanged` only fires while the finger MOVES).
                repaintUnderParkedFinger()
            }
            // IDEMPOTENT (Task A): the hoisted model survives surface switches, so a re-mount of this view
            // must NOT wipe the cache or re-list. `loadIfNeeded` loads exactly once (the first mount);
            // subsequent mounts refresh the entry list in place WITHOUT clearing `decryptedImages` /
            // `displayDecrypting`, so returning to the Stream shows the already-decrypted feed instantly.
            // Load the feed (once), then warm the WHOLE feed into the on-disk cache in the background
            // (bounded, .utility) so a later cold relaunch renders entirely from cache with no network
            // (Stream-speed full-feed warming). The visible rows already decrypted at .userInitiated render
            // first; warming trickles in the rest behind them.
            .task { await model.loadIfNeeded(); model.warmEntireFeed() }
            // ViewTime gating (ADR-0022 Slice B). The Stream's on-screen gate tracks this view's lifetime;
            // the active gate tracks scenePhase; the unlocked gate tracks protected-data availability. The
            // sampler accrues ONLY while all three hold and pauses instantly the moment any drops.
            .onAppear {
                model.logLoadingState("view-appear")
                model.setStreamOnScreen(true)
                model.setAppActive(scenePhase == .active)
                model.setDeviceUnlocked(UIApplication.shared.isProtectedDataAvailable)
                // The peek backdrop animates only while the Stream is on-screen AND the app is active, so the
                // rain never runs off-screen or in the background.
                backdropActive = scenePhase == .active
                syncRingNavSpineState()
#if DEBUG
                // Sim-only E2 visual verify: `-StreamingUIStream -StreamE2SimVerify` auto-expands the spine after
                // load so CI / headless sim can screenshot capsules gone without manual left-edge tap.
                if ProcessInfo.processInfo.arguments.contains("-StreamE2SimVerify") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                        withAnimation(.easeOut(duration: 0.22)) { spineExpanded = true }
                        model.publishTimelineSpineRingNavState(shows: showsTimelineSpine, expanded: true)
                    }
                }
#endif
            }
            .onDisappear {
                model.setStreamOnScreen(false)
                model.discardAllDecryptedVideos()
                backdropActive = false   // pause the peek backdrop the instant the Stream leaves the screen
                cancelHideTimer()   // no orphaned timer firing into a torn-down view
                feedScrollIdleWork?.cancel()
                feedScrollIdleWork = nil
                model.setFeedScrolling(false)
                model.publishTimelineSpineRingNavState(shows: false, expanded: false)
                // Same discipline for the PAINT auto-scroll timer: a programmatic surface switch (the hoisted model
                // survives without a re-mount, see header) can drop this view mid-sweep — with the finger parked in
                // an edge band and no `.onEnded` delivered — leaving the repeating timer firing into a torn-down
                // view and `isPaintScrolling` stuck true (which suppresses the feed→thumb auto-track). Mirror
                // `endPaintDrag`'s teardown so no paint state survives the disappear (it no-ops if no sweep ran).
                endPaintDrag()
            }
            .onChange(of: scenePhase) { _, phase in
                model.setAppActive(phase == .active)
                // Pause/resume the peek backdrop with the app's active state (it only animates while foregrounded).
                backdropActive = phase == .active
            }
            // PEEK SINGLE-SOURCE-OF-TRUTH — the model owns the authoritative `peekedID` (the value the overlay
            // displays + the ViewTime sampler accrues to). The local `@State peekedID` mirror only gates the
            // overlay's mount/animation. When the model drops the peek on its OWN — a reload/retract that finds
            // the peeked blob gone from the live set (remote retract / expiry / re-blur) — the view must follow,
            // or the overlay sits over a vanished photo. Observe the model and re-sync the mirror: when the
            // model nils it, animate the overlay out; when it changes id (a browse), keep the mirror in step.
            .onChange(of: model.peekedID) { _, newValue in
                guard peekedID != newValue else { return }
                if newValue == nil {
                    withAnimation(.easeOut(duration: 0.16)) { peekedID = nil }
                    // Live Activity Tap-to-View: leaving one-up drops the transient arrivals filter, so the
                    // user lands back in the full Click stream instead of a filtered single-photo subset.
                    model.clearArrivalsFilter()
                } else {
                    peekedID = newValue
                }
            }
            // Live Activity Tap-to-View: a tile deep link parked a one-up target on the model. Once the
            // Stream has mounted and the feed carries that blob, consume it and enter one-up programmatically
            // via the SAME tap-driven `enterPeek` path (NOT the pinch/enterFocus machinery).
            .onChange(of: model.pendingArrivalsPeek) { _, target in
                focusPendingArrivalsPeekIfReady(target)
            }
            .onChange(of: model.visible.count) { _, _ in
                focusPendingArrivalsPeekIfReady(model.pendingArrivalsPeek)
            }
            .onChange(of: peekedID) { _, _ in
                collapseTimelineSpineIfHidden()
                syncRingNavSpineState()
                // Live Activity Tap-to-View: the deep-link path enters one-up via the local `peekedID`
                // (through `enterPeek`), so "left one-up" is authoritatively the LOCAL mirror dropping to
                // nil — regardless of entry path (tap or deep link) or which nil-side wins the model race.
                // Clear the transient arrivals filter here so the user lands back in the full Click stream.
                if peekedID == nil { model.clearArrivalsFilter() }
            }
            .onChange(of: spineExpanded) { _, _ in syncRingNavSpineState() }
            // Device LOCK / UNLOCK
            // fire even while the Stream stays mounted (a lock while looking), so accrual pauses on lock.
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                model.setDeviceUnlocked(false)
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                model.setDeviceUnlocked(true)
            }
        }
        // C24b — THE SURFACE STAMP. The Stream's own floating toolbar claims AS the Stream, so its glass can
        // never bind a tap observer on another surface. Nothing on the Stream ASKS the claim registry today (the
        // window-level tap observer is the Light Table loupe's), and the ring unmounts this surface while the
        // Light Table is up — but leaving one of the three rooms unstamped is exactly the hole C24b closes, and
        // the enum would be lying about a case nothing sets. See `ChromeTouchClaim`.
        .chromeTouchSurface(.stream)
    }

    // MARK: Focus Mode (the full-screen single-photo viewer over the Stream)

    /// True when the Stream's continuous zoom is sitting on the Feed FLOOR — the finest rung, per-photo, with
    /// the scale at its minimum. ONLY here can a further spread fall into a photo (a spread while buckets are
    /// still visible just keeps collapsing them toward Feed). Both conditions so a spread can't over-shoot the
    /// floor into Focus before the buckets have fully collapsed.
    private var isAtFeedFloor: Bool {
        model.isFeedLevel && model.zoomScale <= StreamZoomScale.minScale + 0.0001
    }

    /// Whether to render the `UICollectionView`-backed grid (`StreamGridView`) rather than the eager gate/empty
    /// branch. If you are reading this to work out which path a photo renders through: it is the CV grid, always.
    ///
    /// THERE IS NO FLAG. The `useCollectionViewGrid` dev toggle is GONE — `94194f6d` deleted the
    /// `model.useCollectionViewGrid &&` clause from the expression below, and the property, its `AppSettings` key
    /// and its Settings > Developer toggle were all retired with it (see the NOTEs in `StreamViewModel` and
    /// `AppSettings`). The CV grid is the Stream's ONE live render path across the whole zoom range, and it cannot
    /// be turned off. The eager branch is NOT a fallback anyone can select.
    ///
    /// This goes FALSE in exactly five states — entitlement-gated, heart-filter-empty, constraint-filter-empty,
    /// and (AS5) genuinely-empty / offline — and in all of them `model.visible` is empty, so no photo grid would
    /// mount anyway. That is the whole job of the eager branch now: it renders those gate/empty screens and
    /// nothing else. The eager per-photo subtree it once carried was unreachable by construction (this property
    /// and the `content()` `if`-chain tested exactly complementary conditions) and has since been DELETED — there
    /// are no eager photo cells left to reach.
    private var useGridFeed: Bool {
        !model.entitlementGated && !model.heartFilterEmpty && !model.constraintFilterEmpty
            && !model.genuinelyEmpty && !model.genuinelyOffline
    }

    /// Spine is hidden only during the unified 1-up overlay — NOT at the Feed floor.
    private var showsTimelineSpine: Bool {
        peekedID == nil
    }

    /// Open the unified 1-up viewer from a pinch-at-feed-floor (no photo under the fingers — selected else newest).
    private func enterPeekFromFeedFloor() {
        let target = model.selectedID ?? model.visible.first?.id
        guard let id = target else { return }
        enterPeek(on: id)
    }

    /// Open the unified 1-up viewer on a specific photo (double-tap entry or pinch-at-floor with a known id).
    private func enterPeek(on id: BlobID) {
        model.peek(id)
        withAnimation(.easeOut(duration: 0.18)) { peekedID = id }
    }

    /// Live Activity Tap-to-View: consume the model's parked one-up target and enter one-up on it, but only
    /// once the feed has actually loaded that blob (the deep link can land before `refresh()` populates
    /// `visible`). Idempotent — consuming nils the target, and we only fire when the id is present and we're
    /// not already peeking it. Uses the tap-driven `enterPeek`, never the pinch/`enterFocus` path.
    private func focusPendingArrivalsPeekIfReady(_ target: BlobID?) {
        guard let target, peekedID != target,
              model.visible.contains(where: { $0.id == target }) else { return }
        _ = model.consumePendingArrivalsPeek()
        enterPeek(on: target)
    }

    // MARK: Paint multi-select (the Apple-Photos drag-to-select sweep)

    /// One paint-drag tick (`.onChanged`). INERT unless select mode is on — in peek/normal mode this bails on the
    /// first tick so the feed scroll / peek-swipe is untouched. On the FIRST live tick it samples the sweep
    /// polarity from the cell under the finger (the start cell sets select-vs-deselect for the whole sweep); on
    /// every tick it hit-tests the cell under the finger and paints it, and drives the edge auto-scroll.
    private func handlePaintDrag(at location: CGPoint) {
        guard model.selectMode else { return }
        // Remember the finger location so the edge auto-scroll can re-paint under a parked finger (see
        // `repaintUnderParkedFinger`). The finger may now sit STILL inside an edge band while the feed scrolls.
        lastPaintLocation = location
        let hit = paintCell(at: location)

        // ARM the sweep on the first tick that lands on a cell — the start cell decides select-vs-deselect. If the
        // drag began in a gap (no cell), we wait for the first cell the finger reaches to set the polarity.
        if paintMode == nil {
            guard let startID = hit else { updateAutoScroll(for: location); return }
            let mode = model.paintMode(startedOn: startID)
            paintMode = mode
            // While painting, OWN the scroll wire (the DRAG → FEED guard) so the edge auto-scroll can move the
            // feed; the feed→thumb auto-track is suppressed for the gesture's life (it resumes on end). This uses
            // the paint-specific `isPaintScrolling` flag — NOT `isDraggingThumb` — so the sweep never spuriously
            // reveals/expands the spine (the spine observes only `isDraggingThumb`).
            isPaintScrolling = true
            if model.applyPaint(to: startID, mode: mode) { lastPaintedID = startID; Haptics.tap() }
            else { lastPaintedID = startID }
            updateAutoScroll(for: location)
            return
        }

        // STEADY STATE — paint the cell under the finger (skipping the one we just painted so a dwell doesn't
        // re-buzz), then update the edge auto-scroll from the finger's depth into the top/bottom band.
        if let mode = paintMode, let id = hit, id != lastPaintedID {
            lastPaintedID = id
            if model.applyPaint(to: id, mode: mode) { Haptics.tap() }
        }
        updateAutoScroll(for: location)
    }

    /// End the paint sweep (`.onEnded`) — tear down the auto-scroll timer, release the scroll wire, and clear the
    /// per-gesture state so the next sweep re-samples its own start cell. NO-OP when no sweep is in flight: this
    /// runs on ANY feed drag-end (the simultaneous gesture fires even with select mode OFF) and from `.onDisappear`,
    /// so it must not touch the scroll wire unless a paint sweep actually owned it — otherwise a plain feed drag
    /// would clobber the (separate) `isPaintScrolling` flag (and, before the split, the thumb-scrub flag).
    private func endPaintDrag() {
        guard isPaintScrolling || paintMode != nil || autoScrollTimer != nil else { return }
        stopAutoScroll()
        paintMode = nil
        lastPaintedID = nil
        lastPaintLocation = nil
        // Release the paint scroll-wire ownership so the feed→thumb auto-track resumes. Uses the paint-specific
        // flag, never `isDraggingThumb`, so ending a sweep can't disturb a genuine thumb-scrub (the two are
        // separate signals — paint owns one finger on the grid, the thumb owns the spine).
        isPaintScrolling = false
    }

    /// RE-PAINT under a STATIONARY finger after the edge auto-scroll moves the feed. The paint sweep is driven by
    /// the DragGesture's `.onChanged`, which only fires when the finger MOVES — but the whole point of edge
    /// auto-scroll is to reach beyond a screenful with the finger PARKED at the viewport edge. As the feed scrolls,
    /// fresh rows slide under the stationary finger; without this they'd be skipped (the gesture never re-fires).
    /// Called when `cellFrames` relays (the scroll settled the cells into new positions) while a sweep is armed: we
    /// re-hit-test the LAST finger location and paint the newly-arrived cell. `lastPaintedID` already guards against
    /// re-painting (and re-haptic-ing) the same cell, so a finger dwelling over one thumb stays a no-op.
    private func repaintUnderParkedFinger() {
        guard model.selectMode, let mode = paintMode, let location = lastPaintLocation else { return }
        guard let id = paintCell(at: location), id != lastPaintedID else { return }
        lastPaintedID = id
        if model.applyPaint(to: id, mode: mode) { Haptics.tap() }
    }

    /// Hit-test the cell under a finger location (in the `.global` space). Returns the id of the cell whose
    /// inset frame contains the point, or nil in a gap / off any cell. The inset (`hitTestInset`) keeps a finger
    /// grazing the gutter between thumbs from painting both.
    private func paintCell(at location: CGPoint) -> BlobID? {
        for (id, rect) in cellFrames where rect.insetBy(dx: PaintTuning.hitTestInset,
                                                        dy: PaintTuning.hitTestInset).contains(location) {
            return id
        }
        return nil
    }

    /// Recompute the edge auto-scroll velocity from the finger's depth into the top/bottom band, and start/stop
    /// the repeating timer accordingly. The deeper the finger sits in a band, the faster the feed scrolls (a
    /// ramped curve so a finger resting just inside the band crawls). Outside both bands the velocity is 0 and
    /// the timer is torn down — no scroll.
    private func updateAutoScroll(for location: CGPoint) {
        let viewport = paintViewportHeight
        guard viewport > 0 else { stopAutoScroll(); return }
        // The location reads `.global`; convert to a feed-local Y (0 at the viewport top) for the band test.
        let localY = location.y - paintViewportOriginY
        autoScrollVelocity = StreamPaintGeometry.autoScrollVelocity(
            fingerY: localY, viewportHeight: viewport,
            edgeZone: PaintTuning.edgeZoneHeight,
            maxPerSecond: PaintTuning.autoScrollMaxFractionPerSecond,
            rampExponent: PaintTuning.autoScrollRampExponent)
        if autoScrollVelocity == 0 { stopAutoScroll() } else { startAutoScroll() }
    }

    /// Start (or keep alive) the repeating auto-scroll timer. Each tick nudges `scrollFraction` by the live
    /// per-tick delta (velocity × tick); the existing DRAG → FEED `.onChange(of: scrollFraction)` wire (which we
    /// hold open via `isPaintScrolling`) animates the feed to the new fraction. Clamped to 0...1.
    private func startAutoScroll() {
        guard autoScrollTimer == nil else { return }
        // AF99b — the Settings > Developer > Ticks "Stream paint auto-scroll" switch, consulted where the timer
        // is SCHEDULED. Off means no repeating main-runloop timer exists at all (the sweep simply does not
        // auto-scroll); live by construction, since this is re-read every time a finger enters an edge band.
        guard AppSettings.storedTickStreamAutoScroll() else { return }
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: PaintTuning.autoScrollTick, repeats: true) { _ in
            Task { @MainActor in
                let delta = autoScrollVelocity * CGFloat(PaintTuning.autoScrollTick)
                guard delta != 0 else { return }
                scrollFraction = max(0, min(1, scrollFraction + delta))
            }
        }
    }

    /// Tear down the auto-scroll timer + zero the velocity (the finger left the band, or the sweep ended).
    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        autoScrollVelocity = 0
    }

    /// The unified 1-up overlay — present while a photo is peeked. Continuous pinch zoom, browse-at-fit, pan-when-
    /// zoomed, tap-out dismiss. The model owns `peekedID`; this mirrors it for animation. `topInset` is the
    /// Dynamic-Island-clearing inset (the SAME `StreamScrubBucketStripLayout` measure the scrub strip uses),
    /// threaded down so the provenance info pill rides just below the Island rather than under it.
    @ViewBuilder
    private func peekOverlay(topInset: CGFloat) -> some View {
        if let id = peekedID {
            StreamPeekOverlay(
                model: model,
                peekedID: id,
                onDismiss: { model.endPeek(); withAnimation(.easeOut(duration: 0.16)) { peekedID = nil } },
                active: backdropActive,
                provenanceTopInset: topInset
            )
            .transition(.opacity)
            .ignoresSafeArea()
        }
    }

    // MARK: Body sub-views (kept separate so `body` type-checks fast — issue #3)

    /// The Stream content ZStack: the full-width FEED with the auto-hiding spine + edge-reveal overlays, the
    /// status banner, and the DEBUG auto-track HUD. Factored out of `body` so each is its own (smaller) typed
    /// expression — the combined mega-chain tripped SourceKit's type-check timeout once the Item-4 overlays
    /// landed.
    private func streamContent(gridContentWidth: CGFloat, scrubStripTopInset: CGFloat) -> some View {
        ZStack(alignment: .top) {
            StreamingTheme.Palette.bg.ignoresSafeArea()

            // The Stream surface is now just THREE things (§15.2 / #494): the vertical photo FEED (full width),
            // the auto-hiding LEFT-EDGE timeline spine (a transient overlay on the feed's leading edge), and the
            // ONE floating pill (the overlay further below). No top app bar, no bottom action bar — all chrome
            // moved into the pill.
            //
            // THE GRID (spine re-host). The WHOLE zoom range renders through the `UICollectionView`-backed
            // `StreamGridView` — this is the live path, not a flagged option (see `useGridFeed`). The Timeline
            // Spine + the ViewTime heatmap are re-hosted onto the grid's own scroll: the grid's
            // `scrollViewDidScroll` publishes the auto-track fraction + thumb proportion + the visible-block area
            // shares/heights through the model bridge, and the spine's drag / tap-to-jump scroll the collection
            // view through `model.gridRequestScroll`. So the SAME spine + edge-reveal overlays mount here, bound to
            // the grid bridge instead of the eager `@State`. The `else` arm below is reached ONLY by the three
            // empty/gate states, where `model.visible` is empty — it renders those screens and nothing else.
            if useGridFeed {
                StreamGridView(model: model,
                               onPeek: { enterPeek(on: $0) },
                               onFocus: { enterPeek(on: $0) })
                    .padding(.top, 8)
                    .accessibilityIdentifier("stream-collectionview-grid")
                    .overlay(alignment: .leading) {
                        if showsTimelineSpine { gridSpineOverlay(gridContentWidth: gridContentWidth) }
                    }
                    .overlay(alignment: .leading) {
                        if showsTimelineSpine { edgeRevealAffordance }
                    }
            } else {
                feed
                    .padding(.top, 8)
                    .overlay(alignment: .leading) {
                        if showsTimelineSpine { spineOverlay(gridContentWidth: gridContentWidth) }
                    }
                    .overlay(alignment: .leading) {
                        if showsTimelineSpine { edgeRevealAffordance }
                    }
            }

            if let status = model.status {
                StatusBanner(text: status, bottomInset: 72, accessibilityID: "stream-status")
                    .transition(.opacity)
            }

            // X21 Option C — sticky top-of-feed glass strip while scrubbing (spine thumb OR normal feed
            // scroll). Localized overlay so empty-state work elsewhere in this ZStack merges cleanly.
            scrubBucketStripOverlay(topInset: scrubStripTopInset)
        }
    }

    /// X21 — Option C scrub bucket strip. Active during spine-thumb scrub OR normal feed scroll
    /// (`feedIsScrolling`). Grid path observes `spineScroll` so fraction ticks stay cheap; eager path
    /// reads the local `@State` fraction. `topInset` clears the Dynamic Island (provenance discipline).
    @ViewBuilder
    private func scrubBucketStripOverlay(topInset: CGFloat) -> some View {
        let active = StreamScrubBucketStripLayout.isActive(
            isDraggingThumb: isDraggingThumb, feedIsScrolling: model.feedIsScrolling)
        if useGridFeed {
            StreamScrubBucketStripHost(
                model: model,
                scroll: model.spineScroll,
                isActive: active,
                topInset: topInset
            )
        } else {
            StreamScrubBucketStrip(
                label: model.scrubBucketLabel(forFraction: scrollFraction),
                isActive: active,
                filterGlyphs: model.scrubActiveFilterGlyphs,
                topInset: topInset
            )
        }
    }

    /// The cold-start spinner: a centered `ProgressView` over the (otherwise black) Stream background, so a
    /// fresh launch reads as "loading" while the K37 retry loop waits for the session/Click-world to become
    /// ready AND while the first tiles decrypt — never a bare black screen that then suddenly pops photos in.
    /// Monochrome, matching the rest of the Stream's ink palette (no new colours).
    private var coldStartLoadingOverlay: some View {
        ZStack {
            // The Stream ground under the spinner, so the black grid tiles can't bleed through while it's up.
            StreamingTheme.Palette.bg.ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(StreamingTheme.Palette.ink)
                Text("Loading your Stream…")
                    .font(StreamingTheme.Fonts.caption(12))
                    .foregroundStyle(StreamingTheme.Palette.inkFaint)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .transition(.opacity)
        .allowsHitTesting(false)
        .accessibilityIdentifier("stream-cold-start-loading")
    }

    /// THE ONE FLOATING PILL — the Stream's consolidated chrome (Inbound|Outbound direction, the per-Click
    /// display filters, the Feed/5-min/30-min/Day zoom, and the selected-photo Download / Retract), all on the
    /// SAME FloatingToolPill the camera and Light Table use (§15.2 / #494). Mounted in its own full-screen
    /// reader (`.ignoresSafeArea`) so it free-floats + drags edge to edge, exactly like the camera pill. Its
    /// rest position persists per-orientation under the `.stream` surface key. Factored out of `body` so the
    /// big initializer is its own typed expression (issue #3).
    private var pillOverlay: some View {
        Group {
            if !model.streamBeansHidden {
                GeometryReader { proxy in
                    FloatingToolPill(
                        surface: .stream,
                        tools: [],
                        safeFrame: streamPillSafeFrame(proxy: proxy),
                        coordinateSpaceName: Self.streamPillSpace,
                        restFor: { AppSettings.storedPillRest(for: $0, orientation: $1) },
                        onRestChanged: { AppSettings.storedSetPillRest($2, for: $0, orientation: $1) },
                        systemControls: systemControls,
                        chrome: streamPillChrome,
                        composeEnv: PillComposeEnv(
                            surface: .stream,
                            selectionCount: model.batchDownloadCount
                        ),
                        streamViewConstrained: { model.streamViewConstrained }
                    )
                    .id(model.toolbarChromeEpoch)
                    .coordinateSpace(name: Self.streamPillSpace)
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(model.feedIsScrolling ? nil : .easeInOut(duration: 0.22),
                   value: model.streamBeansHidden)
    }

    // MARK: The one floating pill — chrome consolidation (§15.2 / #494)

    private static let streamPillSpace = "streamPill"

    /// The device-true safe frame the Stream pill free-floats + clamps inside. Insets the full reader so the
    /// default top-centre rest clears the Dynamic Island and the pill never tucks under a screen edge; the user
    /// can then drag it anywhere on-screen (the rest persists per-orientation).
    private func streamPillSafeFrame(proxy: GeometryProxy) -> CGRect {
        let f = proxy.frame(in: .local)
        let top: CGFloat = 56
        let bottom: CGFloat = 40
        let side: CGFloat = 8
        return CGRect(x: f.minX + side, y: f.minY + top,
                      width: max(0, f.width - side * 2),
                      height: max(0, f.height - top - bottom))
    }

    /// Build the redesigned Stream pill chrome (Direction · Select · Filters · Clicks · Misc).
    private var streamPillChrome: PillChrome {
        let clicks = model.clicks
        let sel = model.selectedEntry()
        return PillChromeBuilders.stream(PillChromeBuilders.StreamInputs(
            directionGlyph: { model.side.directionGlyph },
            directionWord: { model.side.directionWord },
            setDirection: { raw in
                if let side = StreamSide(rawValue: raw) {
                    withAnimation { model.side = side }
                }
            },
            currentDirection: { model.side.rawValue },
            // AF6 — badge count per direction option. The option id IS the StreamSide rawValue
            // ("both"|"inbound"|"outbound"), the same mapping `setDirection` uses above.
            directionCount: { raw in
                StreamSide(rawValue: raw).map { model.directionCount($0) } ?? 0
            },
            selectOn: { model.selectMode },
            setSelect: { on in withAnimation { model.setSelectMode(on) } },
            heartOn: { model.heartFilterOn },
            heartCount: { model.heartFilterPreviewCount },
            setHeart: { on in withAnimation { model.heartFilterOn = on } },
            showHiddenOn: { model.showHiddenPhotos },
            showHiddenCount: { model.showHiddenFilterPreviewCount },
            setShowHidden: { on in withAnimation { model.showHiddenPhotos = on } },
            unseenOn: { model.unseenFilterOn },
            unseenCount: { model.unseenFilterPreviewCount },
            setUnseen: { on in withAnimation { model.unseenFilterOn = on } },
            clickChips: {
                clicks.map { c in (id: c.id.uuidString, name: c.name, on: !model.isHidden(c.id)) }
            },
            // AF49 — badge count per Click tile. The tile id IS the Click's `uuidString`, the same mapping
            // `clickChips` vends above and `toggleClick` resolves below.
            clickCount: { idString in
                UUID(uuidString: idString).map { model.clickCount($0) } ?? 0
            },
            toggleClick: { idString in
                if let c = clicks.first(where: { $0.id.uuidString == idString }) {
                    withAnimation { model.toggleHidden(c.id) }
                }
            },
            selectionCount: { model.batchDownloadCount },
            canDownload: { sel != nil || model.batchDownloadCount > 0 },
            onDownload: {
                if model.batchDownloadCount > 0 {
                    model.batchDownloadSelected()
                } else if let s = sel {
                    model.download(s.id)
                }
            },
            canRetract: { sel?.side == .outbound },
            onRetract: { if let s = sel { model.retract(s.id) } },
            // AF23 — the Filters L2 top-left "Clear all filters" control resets every active filter
            // (display toggles + per-Click + Direction).
            clearFilters: { withAnimation { model.clearAllFilters() } },
            nav: systemControls.map { PillChromeBuilders.NavInputs(from: $0) }
        ))
    }

    /// Legacy StreamPillChrome — retained for any mid-migration callers; Stream pill now uses `streamPillChrome`.
    private var streamChrome: StreamPillChrome {
        let clicks = model.clicks
        let sel = model.selectedEntry()
        return StreamPillChrome(
            directionGlyph: model.side.directionGlyph,
            directionWord: model.side.directionWord,
            cycleDirection: { withAnimation { model.cycleSide() } },
            selectOn: model.selectMode,
            setSelectMode: { on in withAnimation { model.setSelectMode(on) } },
            selectionCount: model.batchDownloadCount,
            canBatchDownload: model.batchDownloadCount > 0,
            onBatchDownload: { model.batchDownloadSelected() },
            clicks: clicks.map { c in
                StreamPillChrome.ClickChip(id: c.id.uuidString, name: c.name, on: !model.isHidden(c.id))
            },
            toggleClick: { idString in
                if let c = clicks.first(where: { $0.id.uuidString == idString }) {
                    withAnimation { model.toggleHidden(c.id) }
                }
            },
            heartFilterOn: model.heartFilterOn,
            setHeartFilter: { on in withAnimation { model.heartFilterOn = on } },
            showHiddenPhotos: model.showHiddenPhotos,
            setShowHiddenPhotos: { on in withAnimation { model.showHiddenPhotos = on } },
            unseenFilterOn: model.unseenFilterOn,
            unseenCount: model.inboundUnseenCount,
            setUnseenFilter: { on in withAnimation { model.unseenFilterOn = on } },
            selectedLabel: sel.map { "\(model.clickName($0.clickID)) · \(StreamViewModel.fmt($0.uploadedAt))" },
            canDownload: sel != nil,
            canRetract: sel?.side == .outbound,
            onDownload: { if let s = sel { model.download(s.id) } },
            onRetract: { if let s = sel { model.retract(s.id) } }
        )
    }

    // MARK: The sliver ⇄ expanding spine overlay (Item 4 + 4-refine + Item 6)

    /// The spine as a TRANSPARENT overlay pinned to the feed's leading edge, ALWAYS present (4-refine). It renders
    /// either as the slim COLLAPSED sliver (`collapsed: !spineExpanded`) or the full EXPANDED spine; the `.frame`
    /// width + opacity animate between the two. A4 — there is NO material backdrop: the gutter is clear so the
    /// full-width photo shows straight through (the founder chose transparent). The model's `spineMarks` /
    /// `spineMarkWeights(feedWidth:)` read the SAME full grid content width the feed blocks use, so the marks stay
    /// 1:1 with the blocks even though the feed is full-width.
    private func spineOverlay(gridContentWidth: CGFloat) -> some View {
        TimelineSpine(model: model,
                      scrollFraction: $scrollFraction,
                      thumbHeightFraction: $thumbHeightFraction,
                      isDragging: $isDraggingThumb,
                      // DEV-ONLY (Item 4): a secret double-tap on the scrubber thumb zeroes ALL ViewTime so the
                      // heatmap can be re-tested from black. `#if DEBUG` so the closure is nil on the production
                      // build — the gesture is then never even attached (see SecretResetGesture).
                      onSecretReset: secretViewTimeReset,
                      feedWidth: gridContentWidth,
                      collapsed: !spineExpanded,
                      sliverWidth: Self.sliverWidth,
                      // TAP-TO-JUMP (Item 6): a tap on the expanded spine's cold track jumps the feed there. Only
                      // wired when expanded — the collapsed sliver's tap EXPANDS instead (reveal-then-jump), and
                      // the edge affordance below owns that.
                      onTrackJump: spineExpanded ? { frac in jumpFeed(to: frac) } : nil)
            // A4 — NO material backdrop: the gutter is a clear fill so the photo shows straight through (a SwiftUI
            // material over the grid can't sample it and painted a dark band). The marks + thumb (or the compressed
            // sliver) composite on the transparent overlay. Width ANIMATES between the sliver and the full spine.
            .background(Color.clear)
            .frame(width: spineExpanded ? StreamingTheme.Metrics.spineWidth : Self.sliverWidth)
            .opacity(spineExpanded ? 1 : 0.85)
            .padding(.top, 8)
            // Any interaction with the spine itself (a scrub, the dev double-tap) re-expands + re-arms the idle
            // countdown — but NOT while the thumb is mid-drag (that pins it open until release).
            .onChange(of: isDraggingThumb) { _, dragging in
                if dragging { cancelHideTimer() } else { expandSpine() }
            }
            .animation(model.feedIsScrolling ? nil : .easeInOut(duration: 0.22), value: spineExpanded)
            .accessibilityIdentifier("stream-spine-overlay")
    }

    /// The spine overlay RE-HOSTED onto the `UICollectionView` grid (Stream grid rebuild — spine re-host). It is
    /// the SAME `TimelineSpine` view + the same frosted leading-edge styling + the same sliver⇄expand lifecycle as
    /// `spineOverlay`, with TWO wires re-routed onto the grid bridge instead of the eager `@State`:
    ///   - FEED → THUMB: the thumb position + height read `model.spineScroll` (X31 spine-only bridge),
    ///     which the grid's `scrollViewDidScroll` publishes. A binding into `fraction` lets the thumb's
    ///     drag write a target fraction the model forwards to the grid (below). `isDragging` writes the model's
    ///     drag guard so the grid stands its auto-track down during a scrub.
    ///   - DRAG → FEED / TAP-TO-JUMP: a `scrollFraction` change WHILE dragging, or a track tap, calls
    ///     `model.gridRequestScroll(toFraction:)` → the Coordinator scrolls the collection view (the grid analogue
    ///     of the eager `scrollFeed`). The reveal / idle-collapse share the SAME `spineExpanded` state + helpers.
    private func gridSpineOverlay(gridContentWidth: CGFloat) -> some View {
        StreamGridSpineChrome(
            model: model,
            scroll: model.spineScroll,
            isDraggingThumb: $isDraggingThumb,
            spineExpanded: spineExpanded,
            feedWidth: gridContentWidth,
            sliverWidth: Self.sliverWidth,
            secretReset: secretViewTimeReset,
            onExpand: { expandSpine() },
            onCancelHide: { cancelHideTimer() },
            onJump: { frac in gridJump(to: frac) },
            lastRevealOffset: $lastGridRevealOffset
        )
    }

    /// TAP-TO-JUMP on the re-hosted grid spine — scroll the grid to the tapped fraction + re-arm the idle collapse.
    /// The grid analogue of `jumpFeed`; routes through the model bridge to the Coordinator's `scrollGrid`.
    private func gridJump(to frac: CGFloat) {
        model.gridRequestScroll(toFraction: frac)
        scheduleHide(after: Self.idleHideDelay)
        Haptics.tap()
    }

    /// The thin, leading-edge affordance that EXPANDS the spine — present ONLY while it is the collapsed sliver
    /// (once expanded, the spine's own thumb/marks/track own the edge). A tap expands (reveal-then-jump: the
    /// sliver tap never jumps — Item 6); a swipe-RIGHT expands. A `minimumDistance` horizontal drag + a tap so a
    /// vertical scroll passes straight through to the feed (the SwiftUI gesture-starvation class — this strip
    /// must never starve the feed's vertical scroll or taps). It sits OVER the sliver, so tapping the sliver
    /// expands it.
    @ViewBuilder
    private var edgeRevealAffordance: some View {
        if !spineExpanded {
            Color.clear
                .frame(width: Self.edgeRevealWidth)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .accessibilityIdentifier("stream-spine-edge-reveal")
                .accessibilityLabel("Show timeline")
                .onTapGesture { expandSpine() }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 12)
                        .onEnded { v in
                            // Expand ONLY on a rightward, predominantly-horizontal swipe; a vertical drag is left
                            // to the feed's scroll (we don't consume it).
                            if v.translation.width > 12 && abs(v.translation.width) > abs(v.translation.height) {
                                expandSpine()
                            }
                        }
                )
        }
    }

    /// TAP-TO-JUMP (Item 6) — bump the jump token + store the fraction so the feed's `ScrollViewReader` animates
    /// `scrollFeed(to:)` there. Also re-arms the idle-collapse countdown (a jump is an interaction). Reuses the
    /// existing zoom-aware scroll path, so it works at the feed level AND zoomed out.
    private func jumpFeed(to frac: CGFloat) {
        jumpFraction = frac
        jumpToken &+= 1
        scheduleHide(after: Self.idleHideDelay)
        Haptics.tap()
    }

    private func collapseTimelineSpineIfHidden() {
        guard !showsTimelineSpine else { return }
        hideWorkItem?.cancel()
        hideWorkItem = nil
        if spineExpanded {
            withAnimation(.easeInOut(duration: 0.22)) { spineExpanded = false }
            syncRingNavSpineState()
        }
    }

    /// Publishes timeline spine overlay state to the hoisted model so RingNavShell can inset the Stream wrap
    /// peanut handle only while the spine is expanded wide (zero when collapsed/hidden).
    private func syncRingNavSpineState() {
        model.publishTimelineSpineRingNavState(shows: showsTimelineSpine, expanded: spineExpanded)
    }

    private func expandSpine() {
        guard showsTimelineSpine else { return }
        guard TimelineSpineGeometry.revealOnSignal() else { return }
        if !spineExpanded {
            // X31 — mid-scroll width animation + bean-hide ease fights UICollectionView (recording: toolbar
            // vanishes while the finger is still dragging). Snap chrome while the feed is scrolling.
            if model.feedIsScrolling {
                spineExpanded = true
            } else {
                withAnimation(.easeOut(duration: 0.22)) { spineExpanded = true }
            }
        }
        // Publish immediately — do not rely on `.onChange(of: spineExpanded)` alone; bean hide must land in the
        // same runloop as the expand animation (E2, build 1173).
        syncRingNavSpineState()
        scheduleHide(after: Self.idleHideDelay)
    }

    /// (Re)arm the idle-collapse countdown: cancel any pending collapse and schedule a fresh one `delay` seconds
    /// out. Suppressed while the thumb is being dragged — the pure guard `idleHideTimerShouldArm(isDraggingThumb:)`
    /// keeps the spine expanded until the user releases + goes idle (the timer re-arms on the drag-end
    /// `expandSpine`). The collapse itself animates the width + opacity back to the sliver.
    private func scheduleHide(after delay: TimeInterval) {
        cancelHideTimer()
        guard TimelineSpineGeometry.idleHideTimerShouldArm(isDraggingThumb: isDraggingThumb) else { return }
        let work = DispatchWorkItem {
            // Never collapse mid-scrub — a drag that began after the timer armed re-checks here.
            guard !isDraggingThumb else { return }
            withAnimation(.easeInOut(duration: 0.25)) { spineExpanded = false }
            syncRingNavSpineState()
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Cancel any pending idle-collapse (without scheduling a new one). Used when a drag starts so the spine
    /// stays expanded for the whole scrub.
    private func cancelHideTimer() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
    }

    // MARK: The feed
    //
    // SLICE A (ADR-0022 §2.5) — the dead-wire scroll fix, BIDIRECTIONAL. The feed is wrapped in a
    // `ScrollViewReader` so the Spine thumb's drag can `scrollTo` a feed anchor. Two guarded directions keep
    // the drag and the auto-track from fighting (the `isDraggingThumb` guard):
    //   - DRAG → FEED: `.onChange(of: scrollFraction)` fires `scrollTo` ONLY while the thumb is being dragged.
    //   - FEED → THUMB: the scroll-offset signal writes `scrollFraction` ONLY while NOT dragging.
    //
    // THIRD-ATTEMPT FIX (DELIVERABLE 2): the FEED → THUMB half was DEAD ON DEVICE through two prior attempts —
    // both relied on a `GeometryReader` + `.coordinateSpace(name:)` + `.frame(in: .named(...)).minY` probe to
    // report the live scroll offset, and on Carl's iOS that probe did NOT update its reported minY during a
    // UIScrollView scroll (the offset signal never changed, so the thumb sat still). The earlier comments
    // invoked a "Light Table proven teleport-space pattern" that does NOT exist anywhere in the repo. We now
    // drive the auto-track from Apple's `onScrollGeometryChange` (iOS 18+), which fires reliably on every
    // UIScrollView scroll, and keep the old named-space minY preference ONLY as the iOS < 18 fallback.

    private var feed: some View {
        // The named `streamFeed` coordinate space now serves exactly ONE consumer: the iOS < 18 fallback
        // auto-track minY probe (`ScrollOffsetReader`). It sits on the enclosing, non-scrolling
        // `ScrollViewReader` so that probe measures its `minY` against a fixed origin the scroll content moves
        // relative to. The iOS 18+ auto-track does not depend on it at all. (It previously also backed the
        // per-block ViewTime area share; that reporter lived in the eager photo subtree and went with it — the
        // CV grid publishes its own area shares through the model bridge.)
        GeometryReader { outer in
            ScrollViewReader { proxy in
                scrollBody(outer: outer, proxy: proxy)
            }
            // must-fix 4 — the named space sits on the ENCLOSING, NON-SCROLLING `ScrollViewReader` (the fixed
            // child of `outer`), NOT on the ScrollView. So the in-content `ScrollOffsetReader` measures its
            // `minY` against a fixed origin that the scroll content moves relative to. On iOS < 18 (the FALLBACK
            // path) this drives the FEED → THUMB auto-track; on iOS 18+ the `onScrollGeometryChange` modifier
            // drives it instead, leaving this space with no consumer at all.
            .coordinateSpace(name: "streamFeed")
        }
    }

    /// The feed's scroll body, factored out so the `@ViewBuilder` `if #available` branch (iOS 18+
    /// `onScrollGeometryChange` vs the legacy preference reader) stays readable. Both branches drive the SAME
    /// `applyAutoTrack` mapping; only the OFFSET SOURCE differs.
    @ViewBuilder
    private func scrollBody(outer: GeometryProxy, proxy: ScrollViewProxy) -> some View {
        let scroll = ScrollView(.vertical, showsIndicators: false) {
            // A fixed-size offset probe at the TOP of the scroll content (FALLBACK source on iOS < 18). Its
            // minY in `streamFeed` is 0 at rest and goes NEGATIVE as the content scrolls up — the true scroll
            // offset for the legacy preference path.
            ScrollOffsetReader()
                .frame(height: 0)
            content()
        }
        // PULL-TO-REFRESH (Item 3) — unchanged. Composes with the feed scroll, the pinch, and the Spine thumb
        // drag (a sibling view). Fail-loud lives in `model.refresh()`.
        .refreshable { await model.refresh() }

        if #available(iOS 18.0, *) {
            // PRIMARY (DELIVERABLE 2) — Apple's reliable scroll-geometry signal. `onScrollGeometryChange` fires
            // on EVERY scroll on a real UIScrollView (the GeometryReader/named-space minY probe did NOT update
            // mid-scroll on Carl's iOS — the dead wire). We read `contentOffset.y` (0 at top, POSITIVE as the
            // feed scrolls up) and the geometry's own `contentSize` / `containerSize` so the auto-track no
            // longer depends on the preference-measured content/viewport at all. We NEGATE the offset to match
            // `autoTrackFraction`'s sign convention (`offsetMinY`: 0 at top, negative scrolling up). Works in
            // both orientations (the geometry is orientation-agnostic — it reports the live scroll metrics).
            commonWiring(scroll
                .onScrollGeometryChange(for: ScrollProbe.self) { geo in
                    ScrollProbe(offsetY: geo.contentOffset.y,
                                content: geo.contentSize.height,
                                container: geo.containerSize.height)
                } action: { _, p in
                    applyAutoTrack(offsetMinY: -p.offsetY, viewport: p.container,
                                   content: p.content)
                }
                .onScrollPhaseChange { _, phase in
                    // X31 — freeze Matrix rain while the eager ScrollView scrolls.
                    if phase == .idle {
                        model.setFeedScrolling(false)
                    } else {
                        model.setFeedScrolling(true)
                    }
                },
                outer: outer, proxy: proxy)
        } else {
            // FALLBACK (iOS < 18) — the legacy GeometryReader/named-space minY preference. Unchanged behaviour
            // so nothing regresses on iOS 17. `applyAutoTrack` is fed the preference minY + the
            // content-height preference + the enclosing reader's viewport.
            commonWiring(scroll
                .onPreferenceChange(ScrollOffsetKey.self) { off in
                    applyAutoTrack(offsetMinY: off, viewport: outer.size.height,
                                   content: feedContentHeight)
                },
                outer: outer, proxy: proxy)
        }
    }

    /// The wiring shared by BOTH scroll branches: the content-height preference (thumb proportion + the
    /// fallback's auto-track span), the per-block ViewTime area share, the DRAG → FEED programmatic scroll, and
    /// the viewport @State lockstep. Applied to whichever offset-sourced ScrollView the `if #available` picked,
    /// so the two branches differ ONLY in their offset source.
    private func commonWiring(_ scroll: some View, outer: GeometryProxy, proxy: ScrollViewProxy) -> some View {
        scroll
            .onPreferenceChange(FeedContentHeightKey.self) { h in
                feedContentHeight = h
                recomputeThumbHeight()
            }
            // BLOCK AREA SHARES → the ViewTime sampler (Slice B / Item 7b). Each visible block (a feed row or a
            // wrapped bucket) reports its visible-area share; the model splits each block's share across its
            // member photos so a bucket's dwell divides across the photos in it.
            .onPreferenceChange(BlockAreaShareKey.self) { blocks in
                model.setVisibleBlocks(blocks.map {
                    ViewTimeBlockShare(members: $0.members, share: $0.share, height: $0.height)
                })
            }
            // DRAG → FEED (the dead-wire fix). A `scrollFraction` change DURING a thumb drag OR a paint sweep
            // scrolls the feed to the matching anchor. Guarded so the programmatic scroll's own offset echo cannot
            // re-enter and fight the drag. EITHER flag opens the wire: `isDraggingThumb` (the thumb scrub) or
            // `isPaintScrolling` (the paint edge auto-scroll) — the latter holds the wire open WITHOUT revealing
            // the spine.
            .onChange(of: scrollFraction) { _, frac in
                guard TimelineSpineGeometry.dragScrollAllowed(isDragging: isDraggingThumb || isPaintScrolling)
                else { return }
                scrollFeed(to: frac, proxy: proxy)
            }
            // TAP-TO-JUMP → FEED (Item 6). A tap on the expanded spine's cold track bumps `jumpToken`; here the
            // ScrollViewReader ANIMATES the feed to the stored fraction via the SAME zoom-aware `scrollFeed(to:)`
            // path the thumb drag uses (feed photo anchors + zoomed-out cluster-head anchors). Animated, not a
            // teleport. Decoupled from the drag path (its own token) so it never fights the scrub guard.
            .onChange(of: jumpToken) { _, _ in
                withAnimation(.easeInOut(duration: 0.3)) { scrollFeed(to: jumpFraction, proxy: proxy) }
            }
            // The enclosing reader IS the viewport; keep the @State in lockstep so the thumb height (which reads
            // `feedViewportHeight`) stays correct across rotation / pill layout changes.
            .onAppear {
                feedViewportHeight = outer.size.height
                paintViewportHeight = outer.size.height
                paintViewportOriginY = outer.frame(in: .global).minY
                recomputeThumbHeight()
            }
            .onChange(of: outer.size.height) { _, h in feedViewportHeight = h; paintViewportHeight = h; recomputeThumbHeight() }
            .onChange(of: outer.frame(in: .global).minY) { _, y in paintViewportOriginY = y }
    }

    /// The eager branch's content (shared by both the iOS 18+ and the fallback branches). This renders ONLY the
    /// three gate/empty screens — entitlement-gated, heart-filter-empty, constraint-filter-empty — because those
    /// are the exact three states `useGridFeed` goes false in, and `model.visible` is empty in all of them. No
    /// photo ever renders here: the CV grid (`StreamGridView`) is the one live photo path across the whole zoom
    /// range. The eager per-photo subtree that used to hang off this `if`-chain (the Feed-level big-photo rows
    /// and the zoomed-out bucket blocks) was unreachable by construction and has been deleted.
    private func content() -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if model.entitlementGated {
                entitlementGate
            } else if model.heartFilterEmpty {
                // HONEST EMPTY STATE (Heart Slice A) — the heart filter is on but nothing is hearted yet. Never
                // a blank feed. Kept distinct from X20 Option D constraint empty.
                heartFilterEmptyState
            } else if model.constraintFilterEmpty {
                constraintFilterEmptyState
            } else if model.genuinelyOffline {
                // AS5 — the first load FAILED (offline / list error). NOT "nothing shared" — say so honestly and
                // point at pull-to-refresh, so an offline empty is never mistaken for an empty Stream.
                streamOfflineState
            } else if model.genuinelyEmpty {
                // AS5 — loaded, un-gated, and truly nothing has been shared your way yet. The narrative empty
                // state (two variants: in a Click vs no Clicks yet).
                streamEmptyState
            }
            Color.clear.frame(height: 80)   // room for the floating bar
        }
        .padding(.horizontal, Self.contentHPadding).padding(.top, 10)
        // Measure the CONTENT height (for the viewport-proportional thumb + the auto-track span). With only a
        // gate/empty screen left in here, this measures that screen — the CV grid publishes its own content
        // height through the model bridge.
        .background(GeometryReader { g in
            Color.clear.preference(key: FeedContentHeightKey.self, value: g.size.height)
        })
    }

    /// The FEED → THUMB auto-track step, shared by BOTH offset sources (iOS 18+ `onScrollGeometryChange` and the
    /// iOS < 18 preference reader). Suppressed while the thumb is being dragged (the drag owns `scrollFraction`);
    /// publishes the new fraction only past the 0.002 deadband (so the programmatic scroll's own offset echo
    /// cannot thrash). The pure mapping is unit-tested in `TimelineSpineGeometryTests`.
    private func applyAutoTrack(offsetMinY: CGFloat, viewport: CGFloat, content: CGFloat) {
        let f = TimelineSpineGeometry.autoTrackFraction(
            offsetMinY: offsetMinY, viewport: viewport, content: content)
        // AUTO-HIDE REVEAL (Item 4) — the user is scrolling, so show the spine and (re)arm the idle countdown.
        // This is the EXISTING per-scroll signal the brief points at (`onScrollGeometryChange` / the fallback
        // preference), so the spine reveals on every real scroll. We reveal only when the offset genuinely moved
        // (past the auto-track deadband) so a layout-only settle pass doesn't spuriously reveal. A thumb drag
        // keeps it visible via the overlay's own `isDraggingThumb` onChange, so we don't double-reveal here. A
        // PAINT edge auto-scroll also moves the offset, but it must NOT reveal the spine — suppress it via
        // `isPaintScrolling` so a paint sweep never expands the spine through this scroll path either.
        if abs(offsetMinY - lastRevealOffset) > 0.5 {
            lastRevealOffset = offsetMinY
            if !isDraggingThumb && !isPaintScrolling { expandSpine() }
            noteEagerFeedScrolling()
        }
        // Stand the auto-track DOWN during a thumb drag OR a paint sweep — both drive `scrollFraction`
        // programmatically, so the resulting offset echo must not write it back and fight them.
        guard TimelineSpineGeometry.autoTrackAllowed(isDragging: isDraggingThumb || isPaintScrolling) else { return }
        if abs(f - scrollFraction) > 0.002 { scrollFraction = f }
    }

    /// The last scroll offset that triggered a spine reveal — so a layout-only re-measure (which can re-fire the
    /// scroll callback with an UNCHANGED offset) does not spuriously reveal the spine. Seeded to a value the
    /// first real offset (near 0) always differs from, so the first genuine scroll still reveals.
    @State private var lastRevealOffset: CGFloat = .greatestFiniteMagnitude

    /// Grid-path E1 seed for `scrollRevealDecision` — mirrors `lastRevealOffset` on the eager path. Nil until the
    /// first `gridScrollOffsetMinY` sample after mount so Stream entry does not auto-expand the spine.
    @State private var lastGridRevealOffset: CGFloat?

    /// Eager-path scroll-idle arm — clears `feedIsScrolling` shortly after the last offset delta (iOS < 18 has no
    /// `onScrollPhaseChange`).
    @State private var feedScrollIdleWork: DispatchWorkItem?

    /// DEV-ONLY (Item 4): the secret-reset closure handed to the Spine's double-tap. `#if DEBUG` returns a
    /// real closure (zero all ViewTime, fail-loud via a status flash); the Release build returns `nil`, so the
    /// Spine never even attaches the double-tap gesture (defence in depth on the build gate).
    private var secretViewTimeReset: (() -> Void)? {
        #if DEBUG
        return {
            do {
                let n = try model.resetAllViewTimes()
                model.flash("ViewTime reset — \(n) photo\(n == 1 ? "" : "s") back to 0")
                Haptics.tap()
            } catch {
                // FAIL-LOUD (no silent fallbacks): a partial / failed disk zero surfaces.
                model.flash("ViewTime reset failed")
                Haptics.cutTear()
            }
        }
        #else
        return nil
        #endif
    }

    /// Eager-path scroll phase — arms `feedIsScrolling` on genuine offset movement; clears after a short idle
    /// window (iOS < 18 has no `onScrollPhaseChange`). Grid path uses `UIScrollView` delegate instead.
    private func noteEagerFeedScrolling() {
        model.setFeedScrolling(true)
        feedScrollIdleWork?.cancel()
        let work = DispatchWorkItem { model.setFeedScrolling(false) }
        feedScrollIdleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// The viewport-proportional thumb height (ADR-0022 §2.5): `viewport / content`, clamped. 1.0 when
    /// everything fits (a full, non-scrolling thumb); a small value when deeply zoomed in / a long feed.
    private func recomputeThumbHeight() {
        thumbHeightFraction = TimelineSpineGeometry.thumbHeightFraction(
            viewport: feedViewportHeight, content: feedContentHeight)
    }

    /// Scroll the feed to the anchor matching `frac` (0 = newest/top, 1 = oldest/bottom). `frac == 0` is the
    /// top (Now) and `frac == 1` the bottom (oldest), matching the Spine's top=Now orientation (§2.1).
    ///
    /// ZOOM-AWARE (must-fix: the spine drag was dead when zoomed out). The anchor set differs by level:
    ///   - FEED level: the flat `visible` photo rows each carry `.id(p.id)`, so map the fraction onto a photo
    ///     index and `scrollTo` that row.
    ///   - ZOOMED OUT: the rendered hierarchy is wrapped bucket BLOCKS, each carrying `.id(headID)` — NOT the
    ///     flat photo ids. Mapping onto a `visible[idx].id` then hands `scrollTo` an id with no matching `.id()`
    ///     in the view tree (a documented no-op), so the drag did nothing once you pinched out. Map onto
    ///     `clusters()` (the SAME newest-first bucket order the spine marks use) and `scrollTo` the bucket HEAD
    ///     id — the id the block anchors on and `spineMarks` emits — so the thumb drag scrolls the bucket grid.
    /// The non-optional HEAD `BlobID` a wrapped bucket block anchors on for `scrollTo` (must-fix: scrub-to-
    /// scroll when zoomed out). `clusters()` never yields an empty bucket, so the head is always present; the
    /// all-zero UUID is a never-an-anchor-target fallback solely to keep the type non-optional (matching the
    /// `BlobID` `proxy.scrollTo` receives) and stable across renders (no identity churn).
    private func clusterHeadID(_ cluster: (key: Int, entries: [StreamEntry])) -> BlobID {
        cluster.entries.first?.id ?? BlobID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0))
    }

    /// A bucket's `scrollTo` anchor — the COMPOSITE of bucket key, head photo id, and member COUNT (build 1023
    /// drop-bug fix). The composite exists because a head photo id ALONE is STABLE across zoom rungs (the oldest
    /// photo heads its singleton bucket at a fine rung AND the big bucket at a coarse rung), so a head-only
    /// identity let SwiftUI match a stale block from an intermediate rung into the coarse one. Folding the key +
    /// count in means a bucket whose membership changes is NEVER "the same view".
    ///
    /// NOTE: the eager `.id()` anchor this was built to address went with the eager photo subtree, so the
    /// `scrollFeed` bucket branch below no longer has an anchor to resolve (it is reachable only in the three
    /// gate/empty states, where `model.clusters()` is empty and the branch no-ops). The `BucketScrollID` TYPE
    /// remains load-bearing elsewhere: it is the CV grid's diffable `Section.bucket` identity.
    private func clusterScrollID(_ cluster: (key: Int, entries: [StreamEntry])) -> BucketScrollID {
        BucketScrollID(key: cluster.key, head: clusterHeadID(cluster), count: cluster.entries.count)
    }

    private func scrollFeed(to frac: CGFloat, proxy: ScrollViewProxy) {
        if model.isFeedLevel {
            let items = model.visible
            guard let idx = TimelineSpineGeometry.index(forFraction: frac, count: items.count) else { return }
            proxy.scrollTo(items[idx].id, anchor: .top)
        } else {
            let buckets = model.clusters()
            guard let idx = TimelineSpineGeometry.index(forFraction: frac, count: buckets.count) else { return }
            proxy.scrollTo(clusterScrollID(buckets[idx]), anchor: .top)
        }
    }

    private var entitlementGate: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.fill").font(.system(size: 26)).foregroundStyle(StreamingTheme.Palette.inkDim)
            Text("\(model.waitingCount) photos waiting")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(StreamingTheme.Palette.ink)
            Text("Subscribe to receive them. We never show a teaser — only the honest count.")
                .font(StreamingTheme.Fonts.caption(12)).foregroundStyle(StreamingTheme.Palette.inkFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
        .accessibilityIdentifier("stream-entitlement-gate")
    }

    /// HONEST EMPTY STATE (Heart Slice A) — shown when the heart filter is on but nothing is hearted yet, so the
    /// feed is never just blank.
    private var heartFilterEmptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "heart").font(.system(size: 26)).foregroundStyle(StreamingTheme.Palette.inkDim)
            Text("No hearts yet")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(StreamingTheme.Palette.ink)
            Text("Tap the heart on a photo, or let one fill as you look — then it shows up here.")
                .font(StreamingTheme.Fonts.caption(12)).foregroundStyle(StreamingTheme.Palette.inkFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
        .accessibilityIdentifier("stream-heart-filter-empty")
    }

    /// AS5 — the honest "nothing shared with you yet" empty state, in founder voice (plain, warm, honest). Two
    /// copy variants: if you are in at least one Click, the Stream is simply waiting for a photo; if you are in
    /// none, the next step is to join or start one. Hand-rolled to match `heartFilterEmptyState` (the app uses
    /// no `ContentUnavailableView`).
    private var streamEmptyState: some View {
        let inAClick = !model.clicks.isEmpty
        return VStack(spacing: 10) {
            Image(systemName: inAClick ? "tray" : "person.2")
                .font(.system(size: 26))
                .foregroundStyle(StreamingTheme.Palette.inkDim)
            Text(inAClick ? "Nothing shared with you yet" : "You're not in any Clicks yet")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(StreamingTheme.Palette.ink)
                .multilineTextAlignment(.center)
            Text(inAClick
                 ? "When someone in one of your Clicks takes a photo and shares it your way, it lands here. Nothing's arrived yet — that's all this means."
                 : "Join or start one, and photos your people share will show up here.")
                .font(StreamingTheme.Fonts.caption(12))
                .foregroundStyle(StreamingTheme.Palette.inkFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 60)
        .accessibilityIdentifier("stream-genuinely-empty")
    }

    /// AS5 — the OFFLINE / errored-first-load state, kept honestly distinct from `streamEmptyState`: this is NOT
    /// "nothing shared", it's "we couldn't load". Points at pull-to-refresh.
    private var streamOfflineState: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 26))
                .foregroundStyle(StreamingTheme.Palette.inkDim)
            Text("Can't reach your Stream")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(StreamingTheme.Palette.ink)
                .multilineTextAlignment(.center)
            Text("You're offline or we couldn't load your Stream. This isn't 'nothing shared' — check your connection and pull to refresh.")
                .font(StreamingTheme.Fonts.caption(12))
                .foregroundStyle(StreamingTheme.Palette.inkFaint)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 60)
        .accessibilityIdentifier("stream-offline")
    }

    /// X20 Option D — filters and/or hidden Clicks hide every photo. Names the cause; Show everything resets.
    private var constraintFilterEmptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 26))
                .foregroundStyle(StreamingTheme.Palette.inkDim)
            Text(model.constraintEmptySummary)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(StreamingTheme.Palette.ink)
                .multilineTextAlignment(.center)
            Text("Nothing matches the filters you have on.")
                .font(StreamingTheme.Fonts.caption(12))
                .foregroundStyle(StreamingTheme.Palette.inkFaint)
                .multilineTextAlignment(.center)
            VStack(spacing: 10) {
                Button {
                    withAnimation { model.clearAllStreamConstraints() }
                } label: {
                    Text("Show everything")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: 260)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("stream-constraint-empty.show-everything")
                Button {
                    AppSettings.storedSetPillCollapsed(false, for: .stream)
                    model.toolbarChromeEpoch &+= 1
                } label: {
                    Text("Change filters")
                        .font(.system(size: 15, weight: .medium))
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("stream-constraint-empty.change-filters")
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 60)
        .accessibilityIdentifier("stream-constraint-filter-empty")
    }
}

// MARK: - StreamGridSpineChrome (X31)
//
// Observes `StreamSpineScrollBridge` so FEED→THUMB publishes invalidate ONLY this chrome — not Matrix,
// the floating pill, or the UICollectionView representable host. Parent `StreamView` still owns expand /
// hide / jump state via closures.

private struct StreamGridSpineChrome: View {
    @ObservedObject var model: StreamViewModel
    @ObservedObject var scroll: StreamSpineScrollBridge
    @Binding var isDraggingThumb: Bool
    var spineExpanded: Bool
    var feedWidth: CGFloat
    var sliverWidth: CGFloat
    var secretReset: (() -> Void)?
    var onExpand: () -> Void
    var onCancelHide: () -> Void
    var onJump: (CGFloat) -> Void
    @Binding var lastRevealOffset: CGFloat?

    var body: some View {
        let fractionBinding = Binding<CGFloat>(
            get: { scroll.fraction },
            set: { newValue in
                scroll.fraction = newValue
                if isDraggingThumb { model.gridRequestScroll(toFraction: newValue) }
            })
        let draggingBinding = Binding<Bool>(
            get: { isDraggingThumb },
            set: { dragging in
                isDraggingThumb = dragging
                model.gridSpineIsDragging = dragging
            })
        TimelineSpine(model: model,
                      scrollFraction: fractionBinding,
                      thumbHeightFraction: Binding(get: { scroll.thumbHeightFraction },
                                                   set: { scroll.thumbHeightFraction = $0 }),
                      isDragging: draggingBinding,
                      onSecretReset: secretReset,
                      feedWidth: feedWidth,
                      collapsed: !spineExpanded,
                      sliverWidth: sliverWidth,
                      onTrackJump: spineExpanded ? { frac in onJump(frac) } : nil)
            // A4 — NO material backdrop on the GRID-hosted spine: this overlay sits over the `StreamGridView` UIKit
            // collection-view, which a SwiftUI `.ultraThinMaterial` CANNOT sample — it sampled the near-black bg and
            // painted the dark band the founder saw. A clear background lets the photo in the grid layer show
            // straight through (transparent); legibility comes from the spine's own localized mark-column scrim.
            .background(Color.clear)
            .frame(width: spineExpanded ? StreamingTheme.Metrics.spineWidth : sliverWidth)
            .opacity(spineExpanded ? 1 : 0.85)
            .padding(.top, 8)
            .onChange(of: isDraggingThumb) { _, dragging in
                if dragging { onCancelHide() } else { onExpand() }
            }
            // X31 — reveal from scroll-OFFSET deltas (E1), observed on the spine-only bridge.
            .onChange(of: scroll.offsetMinY) { _, offset in
                guard !isDraggingThumb, StreamScrollDecorationPolicy.gridSpineRevealUsesScrollOffset() else { return }
                let d = TimelineSpineGeometry.scrollRevealDecision(offsetMinY: offset,
                                                                   lastOffset: lastRevealOffset)
                lastRevealOffset = d.lastOffset
                if d.reveal { onExpand() }
            }
            .animation(model.feedIsScrolling ? nil : .easeInOut(duration: 0.22), value: spineExpanded)
            .accessibilityIdentifier("stream-spine-overlay")
    }
}

// MARK: - StreamViewHosting — owns the model for callers without a long-lived holder (the dev rig)
//
// `StreamView` now takes its `StreamViewModel` as an `@ObservedObject` (Task A — model hoist), so the
// ring's `RingNavShell` can hold ONE long-lived model across surface switches. Callers that DON'T hold a
// long-lived model (the dev `StreamingUIRoot`, whose `StreamView` is mounted once for the rig's lifetime)
// use this thin wrapper, which owns the model in a `@StateObject` and builds it from the api + readState —
// preserving the previous `StreamView(api:readState:onBack:)` behaviour exactly.
struct StreamViewHosting: View {
    @StateObject private var model: StreamViewModel
    let onBack: () -> Void

    init(api: StreamRelayApiClient, readState: ReadStateStore, onBack: @escaping () -> Void) {
        _model = StateObject(wrappedValue: StreamViewModel(api: api, readState: readState))
        self.onBack = onBack
    }

    var body: some View {
        StreamView(model: model, onBack: onBack)
        #if DEBUG
        // DEV-ONLY true-aspect crop-relax sim harness: under `-StreamingUIGridAspectSeed`, force the new grid ON
        // and seed mixed portrait/landscape decrypted images + aspects so the camera-less simulator can VISUALLY
        // verify the masonry crop-relax (the mock relay otherwise renders aspect-less placeholders). Pure
        // on-device render seed — no relay/Supabase/persistence. Re-seed after each load so a reload's image
        // clear is repopulated.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-StreamingUIGridAspectSeed") else { return }
            await model.loadIfNeeded()
            model.seedMixedAspectImagesForSim()
            // Optionally PARK at a specific continuous rung position so the bench can screenshot the 2-up masonry
            // (e.g. 0.7) or a >=3-up square grid (e.g. 4.0) deterministically — the sim can't drive a real pinch.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-StreamingUIGridPos"), i + 1 < args.count,
               let pos = Double(args[i + 1]) {
                model.setScaleForSimRungPosition(CGFloat(pos))
            }
            // Optional spine-expanded seed for sim screenshots of E2 bean hide (metadata capsules must unmount
            // when HUD reads hidden=1 on the CV grid path). Pair with `-StreamingUIGridAspectSeed`.
            if ProcessInfo.processInfo.arguments.contains("-StreamingUISpineExpandedSeed") {
                model.publishTimelineSpineRingNavState(shows: true, expanded: true)
            }
        }
        #endif
    }
}

// MARK: - Scroll offset plumbing

private struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
private struct ScrollOffsetReader: View {
    var body: some View {
        GeometryReader { geo in
            Color.clear.preference(key: ScrollOffsetKey.self,
                                   value: geo.frame(in: .named("streamFeed")).minY)
        }
    }
}

/// The iOS 18+ `onScrollGeometryChange` probe value (DELIVERABLE 2) — the live UIScrollView scroll metrics the
/// feed → thumb auto-track reads. `Equatable` so SwiftUI only fires the action when one of these actually
/// changes (a cheap, exact change signal — unlike the named-space minY preference that did NOT update
/// mid-scroll on device). `offsetY` is 0 at the top and grows POSITIVE as the feed scrolls up (the view negates
/// it to match `autoTrackFraction`'s sign).
struct ScrollProbe: Equatable {
    let offsetY: CGFloat
    let content: CGFloat
    let container: CGFloat
}

/// The COMPOSITE identity + `scrollTo` anchor of a zoomed-out bucket block (build 1023 drop-bug fix). Folds
/// the bucket `key`, the `head` photo id, and the member `count` into one `Hashable` so a bucket whose
/// membership or granularity changes is a DIFFERENT SwiftUI identity — never matched to a stale block from
/// another zoom rung during the pinch/`setRung` scale animation. `scrollFeed` rebuilds the same value so the
/// spine-drag `proxy.scrollTo` still finds the block.
struct BucketScrollID: Hashable {
    let key: Int
    let head: BlobID
    let count: Int
}

// MARK: - Slice A — viewport-proportional thumb plumbing (content + viewport heights)

/// The eager branch's CONTENT height (its measured `LazyVStack` height — now just the gate/empty screen it
/// renders). With the viewport height it gives the viewport-proportional thumb (`viewport / content`) and the
/// true scrollable span for the auto-track (Item 5). The VIEWPORT height is now the enclosing `GeometryReader`'s
/// own height (read directly), so no separate viewport preference key is needed.
private struct FeedContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Slice B / Item 7b — per-BLOCK visible-area share plumbing (ViewTime area weighting + split accrual)

/// One on-screen BLOCK's visible-area share of the feed viewport, emitted by the block's geometry reporter. A
/// block is a single big-photo feed row (Feed level, one member) OR a wrapped zoomed-out bucket (Item 8, every
/// photo in the bucket). The model splits the block's share evenly across its members (Item 7b) so a bucket's
/// dwell divides across the photos in it — which is what makes the heatmap glow when zoomed out.
struct BlockAreaShare: Equatable {
    let members: [BlobID]
    let share: Double
    /// The block's FULL rendered height in points (must-fix 3) — the spine weights each mark by this so a
    /// wrapped bucket's mark spans the same fraction of the spine that the block spans of the feed. Defaulted
    /// for the Feed-row call sites that pre-date the height plumbing (a feed row's exact height is uniform, so
    /// equal weights remain equal at the Feed level regardless).
    var height: CGFloat = 0
}

/// Collects every visible block's `BlockAreaShare` into one array the feed hands to the ViewTime sampler.
private struct BlockAreaShareKey: PreferenceKey {
    static var defaultValue: [BlockAreaShare] = []
    static func reduce(value: inout [BlockAreaShare], nextValue: () -> [BlockAreaShare]) {
        value.append(contentsOf: nextValue())
    }
}

// MARK: - Paint multi-select plumbing (cell-frame map + auto-scroll ramp)

/// One rendered cell's id + frame (in the `.global` space), the unit the paint sweep's hit-test map is built
/// from. `Equatable` so SwiftUI only re-fires the collector when a frame actually moves (a scroll / zoom relayout).
struct CellFrame: Equatable {
    let id: BlobID
    let rect: CGRect
}

/// Collects every visible grid/feed cell's `CellFrame` into one array the view folds into the paint hit-test
/// lookup. Append-reduce, mirroring `BlockAreaShareKey`.
private struct CellFrameKey: PreferenceKey {
    static var defaultValue: [CellFrame] = []
    static func reduce(value: inout [CellFrame], nextValue: () -> [CellFrame]) {
        value.append(contentsOf: nextValue())
    }
}

/// The pure geometry of the paint sweep's edge auto-scroll — factored out so it is unit-testable away from the
/// gesture. Maps a finger's vertical position to a signed `scrollFraction` velocity (per second): negative (scroll
/// toward the NEWEST/top) when the finger is in the TOP band, positive (toward the OLDEST/bottom) in the BOTTOM
/// band, 0 in the dead zone between them. The deeper into a band the finger sits, the faster — ramped by
/// `rampExponent` so a finger just inside the band crawls and one at the very edge runs.
enum StreamPaintGeometry {
    static func autoScrollVelocity(fingerY: CGFloat, viewportHeight: CGFloat,
                                   edgeZone: CGFloat, maxPerSecond: CGFloat,
                                   rampExponent: CGFloat) -> CGFloat {
        guard viewportHeight > 0, edgeZone > 0 else { return 0 }
        // Clamp the band so the two zones never overlap on a short viewport (each gets at most half the height).
        let band = min(edgeZone, viewportHeight / 2)
        guard band > 0 else { return 0 }
        if fingerY < band {
            // TOP band — scroll toward the NEWEST (fraction → 0), so a NEGATIVE velocity. Depth: 0 at the band's
            // inner edge, 1 at the very top (and beyond, clamped — a finger dragged past the top keeps max speed).
            let depth = max(0, min(1, (band - fingerY) / band))
            return -maxPerSecond * pow(depth, rampExponent)
        }
        if fingerY > viewportHeight - band {
            // BOTTOM band — scroll toward the OLDEST (fraction → 1), a POSITIVE velocity.
            let depth = max(0, min(1, (fingerY - (viewportHeight - band)) / band))
            return maxPerSecond * pow(depth, rampExponent)
        }
        return 0
    }
}

// MARK: - HeartButton (Heart Slice A) — the per-photo heart with a dark-red ViewTime fill
//
// A light/white heart OUTLINE with a subtle shadow so it reads on any photo, plus a DARK-RED fill that rises
// bottom-to-top as the photo's ViewTime accrues (clipped to the heart shape), brimming at the keep threshold.
// `filled` is the EFFECTIVE hearted state (manual choice wins; an auto-full counts) — when effectively hearted
// the heart shows a full solid dark-red regardless of the fill gauge, so the "kept" state always reads clearly.
// Its OWN `Button`, so a tap toggles the heart WITHOUT selecting/opening the photo (a Button consumes its own
// tap; the row's `onTapGesture` does not also fire).
//
// SHARED (Stream wave-2): Focus mode reuses this SAME component so the heart's fill/level is a single source of
// truth — the grid row, the peek, and the Focus overlay all render an identical heart for a given photo.
struct HeartButton: View {
    /// The EFFECTIVE hearted state — drives the solid-vs-gauge appearance.
    let filled: Bool
    /// The bottom-to-top ViewTime fill fraction (0...1) for the gauge sub-state (not-yet-kept photos).
    let fillFraction: Double
    let onTap: () -> Void

    private let size: CGFloat = 22

    /// THE 100% PUMP (Stream wave-2). A ONE-SHOT celebratory pulse when the heart reaches FULL — 3 quick springy
    /// beats over ~0.45s scaling ~1.0 → 1.15 → 1.0, with a single LIGHT haptic on the first beat — then it
    /// settles. It is a COMPLETION signal, not an engagement loop: it fires ONCE on the `false → true` transition
    /// (whether full was reached by dwell crossing the keep threshold or by a manual tap) and never loops or
    /// re-fires while the heart STAYS full. `pumpScale` is the live multiplier the glyph rides; the rising-edge
    /// rule is the pure `StreamHeart.shouldPump`.
    @State private var pumpScale: CGFloat = 1.0

    var body: some View {
        // The heart VISUAL is `HeartGlyph` (fill mask + white outline) — the single source of truth shared with
        // the compact, non-interactive thumb heart in the state-corner cue. FIX 1: the tap is owned by a real
        // `UIControl` (`streamTapZone`) rather than a SwiftUI `Button`, so the Stream grid's single-tap
        // arbitration YIELDS to it (a SwiftUI Button never surfaces as a `UIControl`, so the grid used to steal
        // every heart tap into 1-up). The 100% pump rides the glyph's `scaleEffect` exactly as before.
        HeartGlyph(filled: filled, fillFraction: fillFraction, size: size)
            .frame(width: size + 12, height: size + 12)   // a comfortable tap target around the glyph
            .scaleEffect(pumpScale)   // the 100% pump rides this; 1.0 at rest
            // FIX 3 — tap zone ~2× the glyph (100% margin all round), never below 44pt, so a tap lands even on a
            // small heart. The right-edge zone stays clear of the cell centre, which keeps opening 1-up.
            .streamTapZone(diameter: max(44, size * 2),
                           accessibilityLabel: filled ? "Hearted" : "Heart",
                           onTap: onTap)
            // Fire the one-shot pump on the rising edge into full (false → true). Never on the fall-back-out,
            // never while it stays full — a completion signal, not a loop.
            .onChange(of: filled) { wasFilled, isFilled in
                if StreamHeart.shouldPump(wasFilled: wasFilled, isFilled: isFilled) { pump() }
            }
    }

    /// The one-shot celebratory pulse: a light haptic on the FIRST beat, then 3 quick springy beats
    /// (~1.0 → 1.15 → 1.0 over ~0.45s) and settle. Guarded by the rising-edge `onChange` so it never loops.
    private func pump() {
        Haptics.tap()   // a LIGHT impact on the first beat (the completion cue)
        let beat = 0.15
        // Beat 1: spring up to the peak.
        withAnimation(.spring(response: beat, dampingFraction: 0.55)) { pumpScale = 1.15 }
        // Beat 2: settle back toward rest…
        DispatchQueue.main.asyncAfter(deadline: .now() + beat) {
            withAnimation(.spring(response: beat, dampingFraction: 0.6)) { pumpScale = 1.04 }
            // Beat 3: a small final bob to rest, so the pulse reads as three quick beats then still.
            DispatchQueue.main.asyncAfter(deadline: .now() + beat) {
                withAnimation(.spring(response: beat, dampingFraction: 0.75)) { pumpScale = 1.0 }
            }
        }
    }
}

// MARK: - StreamPeekOverlay — unified 1-up viewer over the hazy grid (item 4 + 2026-07-05)
//
// One overlay for grid-tap, double-tap, and pinch-at-feed-floor entry. Opens at feed-scale with the approved
// five-photo vertical wheel (two newer above, two older below); pinch continues zooming on the SAME surface.
// Tap outside dismisses at any zoom level (primary exit); pinch-in past feed-scale dismisses to grid (secondary).
// Centre photo respects true aspect (portrait/landscape); sidecars are desaturated context only at feed-scale.
private struct StreamPeekOverlay: View {
    @ObservedObject var model: StreamViewModel
    /// The id the overlay was raised on (presence anchor). The LIVE id is `model.peekedID`.
    let peekedID: BlobID
    let onDismiss: () -> Void
    /// Whether the peek backdrop's Matrix rain animates (paused off-screen / backgrounded). Fed from the
    /// Stream's `backdropActive` lifecycle.
    var active: Bool = false
    /// Dynamic-Island-clearing top inset for the provenance info pill (threaded from the Stream body's root
    /// safe-area reader, since this overlay `.ignoresSafeArea()`). Floors to the same Island fraction the scrub
    /// strip uses, so the pill never tucks under the Island when a nested reader under-reports the inset.
    var provenanceTopInset: CGFloat = 0

    private var liveID: BlobID { model.peekedID ?? peekedID }

    /// K2 — how far the swipe has pulled toward its side icon, 0…1, for scaling that icon. Only the icon on the
    /// side you are pulling toward grows (swipe-right → heart, swipe-left → eye); the other stays at rest.
    private var swipeProgress: Double {
        Double(min(abs(swipeX) / swipeCommitDistance, 1))
    }
    /// The trailing HEART's scale — grows up to ~1.5x as a swipe-RIGHT pulls the photo toward it.
    private var heartSwipeScale: CGFloat {
        swipeX > 0 ? 1 + 0.5 * CGFloat(swipeProgress) : 1
    }
    /// The leading EYE's scale — grows up to ~1.5x as a swipe-LEFT pulls the photo toward it.
    private var hideSwipeScale: CGFloat {
        swipeX < 0 ? 1 + 0.5 * CGFloat(swipeProgress) : 1
    }

    @State private var zoomState = FocusZoomState()
    @State private var pan: CGSize = .zero
    @State private var panAtDragStart: CGSize = .zero
    @State private var lastMagnification: CGFloat = 1
    @State private var dismissedThisPinch = false

    @State private var lastBrowse: FocusBrowse.BrowseDirection = .older
    @State private var browsedThisDrag = false

    // K2 — the horizontal HIDE / LOVE swipe, restored. A predominantly-horizontal drag at fit (not zoomed, not a
    // vertical browse) pulls toward one of the two side icons: swipe-RIGHT toward the trailing heart LOVES the
    // photo; swipe-LEFT toward the leading eye HIDES it. `swipeX` is the live signed travel (points), and the
    // targeted side icon ENLARGES as you pull (`heartSwipeScale` / `hideSwipeScale`) so the affordance grows into
    // the gesture, then commits + resets on release past the threshold. Axis is chosen once per drag
    // (`horizontalSwipeLatched`) so a single gesture is either a browse OR a hide/love, never both.
    @State private var swipeX: CGFloat = 0
    @State private var horizontalSwipeLatched = false

    /// Points of horizontal pull needed to commit a hide/love. A deliberate flick, clear of an accidental nudge.
    private let swipeCommitDistance: CGFloat = 90

    /// K2 — the side action label ("Love" / "Hide") that grows in beneath its icon as the swipe nears commit.
    /// Fades + scales up with `swipeProgress`; empty (zero opacity/scale) at rest so it clears on a below-threshold
    /// release. It carries the SAME edge inset as its icon and NO greedy spacer, so the enclosing VStack stays
    /// icon-width and the label sits directly under its own icon (heart on the right, eye on the left) rather than
    /// stretching across and landing on the far side.
    @ViewBuilder
    private func swipeLabel(_ text: String, showing: Bool, edgeInset: CGFloat) -> some View {
        let progress = showing ? CGFloat(swipeProgress) : 0
        // Only fade the label with the swipe — the SIZE now comes from the shared group scale applied to the
        // icon+label VStack (`heartSwipeScale` / `hideSwipeScale`), so the label grows and shrinks in lockstep
        // with its icon rather than at its own fixed size.
        Text(text)
            // 75% of the previous `.caption` (~12pt) so the label reads as a small tag attached to its icon.
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
            .padding(.horizontal, edgeInset)
            .opacity(Double(progress))
            .allowsHitTesting(false)
    }

    var body: some View {
        GeometryReader { geo in
            let aperture = geo.size
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { onDismiss() }
                    .accessibilityIdentifier("stream-peek-backdrop")

                MatrixBackdrop(active: active, ink: .dark, maxOpacity: 0.5)
                    .allowsHitTesting(false)

                if zoomState.isSnapped {
                    fivePhotoWheel(aperture: aperture)
                }

                photoLayer(aperture: aperture)
                    .id(liveID)
                    // K2 — the photo slides with the live hide/love swipe so the gesture reads as pulling the
                    // photo toward its side icon; springs back on release (unless the swipe committed).
                    .offset(x: swipeX)
                    .transition(slide)
                    .zIndex(20)
            }
            .overlay(alignment: .trailing) {
                // Trailing-aligned column so BOTH the heart and its "Love" label sit at the RIGHT edge (the
                // HUD's own HStack pushes the icon right; the .trailing alignment keeps the label under it).
                // K2 — icon + label are ONE unit: the shared swipe scale is applied to the whole VStack so the
                // "Love" label grows and shrinks in lockstep with the heart as swipeProgress rises and falls.
                VStack(alignment: .trailing, spacing: 2) {
                    StreamHeartHUD(filled: model.effectiveHearted(liveID),
                                   fillFraction: model.heartFillFraction(liveID),
                                   placement: .screenTrailingCenter(trailingInset: 12),
                                   onTap: { model.toggleFavourite(liveID) })
                        .id(liveID)
                        .accessibilityIdentifier("stream-peek-heart")
                    // K2 — a "Love" label fades in beneath the heart as a swipe-RIGHT nears its commit; it clears
                    // when the swipe releases below threshold or reverses direction.
                    swipeLabel("Love", showing: swipeX > 0, edgeInset: 12)
                }
                .scaleEffect(heartSwipeScale, anchor: .trailing)
            }
            .overlay(alignment: .leading) {
                // K2 — icon + label are ONE unit (shared swipe scale on the whole VStack), so the "Hide" label
                // grows/shrinks in lockstep with the eye.
                VStack(alignment: .leading, spacing: 2) {
                    StreamHideHUD(hidden: model.isPhotoHidden(liveID),
                                  placement: .screenLeadingCenter(leadingInset: 12)) {
                        if model.isPhotoHidden(liveID) {
                            model.unhidePhoto(liveID)
                        } else {
                            model.hidePhoto(liveID)
                            onDismiss()
                        }
                    }
                    .accessibilityIdentifier("stream-peek-hide")
                    // K2 — a "Hide" label fades in beneath the eye as a swipe-LEFT nears its commit.
                    swipeLabel("Hide", showing: swipeX < 0, edgeInset: 12)
                }
                .scaleEffect(hideSwipeScale, anchor: .leading)
            }
            .simultaneousGesture(pinch(aperture: aperture))
            .simultaneousGesture(drag(aperture: aperture))
            .highPriorityGesture(doubleTap(aperture: aperture))
            .overlay(alignment: .topLeading) { provenanceInfoOverlay(aperture: aperture) }
        }
        .accessibilityIdentifier("stream-peek")
        .onChange(of: model.peekedID) { _, newValue in
            guard newValue != nil else { return }
            zoomState.snapToFit()
            pan = .zero
            panAtDragStart = .zero
            model.ensureDecryptedForDisplay(liveID)
            warmWheelNeighbours()
        }
        .onAppear {
            model.ensureDecryptedForDisplay(liveID)
            warmWheelNeighbours()
        }
    }

    /// The approved one-up carousel: two newer side/undercards, active foreground, and two older side/undercards.
    private func fivePhotoWheel(aperture: CGSize) -> some View {
        ZStack {
            ForEach(wheelCards()) { card in
                adjacentCard(id: card.id, slot: card.slot, aperture: aperture)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.22), value: liveID)
    }

    private func adjacentCard(id: BlobID, slot: Int, aperture: CGSize) -> some View {
        let layout = StreamTriageCarousel.layout(for: slot, apertureHeight: aperture.height)
        let treatment = StreamTriageCarousel.sidecarTreatment(for: slot)
        let sidecar = StreamPeekGeometry.sidecarFrame(in: aperture, slot: slot)
        // K3 — the peek cards TUCK BEHIND the card in front (main in front of the second, second in front of the
        // third), each showing only a ~5% sliver past the front card's edge. To tuck, a card must extend back
        // UNDER the front card, so its render height is the exposed sliver PLUS a hidden `tuck` depth; it is then
        // offset so only `exposed` pokes past the front edge. `direction` is up (-1) for newer slots (above the
        // main), down (+1) for older (below). No gap — a slight overlap under the front card, so they read as a
        // clean stacked-behind deck, not three floating cards.
        let mainHalf = feedFrame(for: liveID, in: aperture).height / 2
        let direction: CGFloat = slot < 0 ? -1 : 1
        let distance = abs(slot)
        let exposed = sidecar.height                       // the 5%-of-screen-height sliver Carl asked for
        let tuck = exposed                                 // hidden depth that slides behind the front card
        let cardHeight = exposed + tuck
        // Outer edge of THIS card = main edge + (distance * exposed). Its centre sits half a card-height inward
        // from that outer edge, so the inner `tuck` overlaps behind the front card.
        let outerEdge = mainHalf + CGFloat(distance) * exposed
        let yOffset = direction * (outerEdge - cardHeight / 2)
        // Inner corners SQUARE (the edge facing the main photo tucks under it); only the OUTER two corners round.
        let topAbove = slot < 0                            // this card sits ABOVE the main photo
        let corner: CGFloat = 16
        let cardShape = UnevenRoundedRectangle(
            topLeadingRadius: topAbove ? corner : 0,
            bottomLeadingRadius: topAbove ? 0 : corner,
            bottomTrailingRadius: topAbove ? 0 : corner,
            topTrailingRadius: topAbove ? corner : 0,
            style: .continuous)
        return Group {
            if model.bytesEncrypted {
                StreamProtectedMediaContent(model: model, id: id, big: true)
            } else if let entry = model.visible.first(where: { $0.id == id }) {
                ScenePlaceholder(seed: entry.renderSeed, faceCount: entry.faceCount, big: true)
            } else {
                EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(id), failed: model.displayDecryptDidFail(id), retiredWorld: model.displayIsRetiredWorld(id), onRetry: { model.retryDisplayDecrypt(id) })
            }
        }
        .frame(width: sidecar.width, height: cardHeight)
        .background(Color.black)
        .saturation(treatment.saturation)
        .brightness(treatment.brightness)
        .clipShape(cardShape)
        .overlay(cardShape.fill(Color.black.opacity(treatment.tintOpacity)))
        .overlay(cardShape.strokeBorder(StreamingTheme.Palette.hairline2, lineWidth: 1))
        .scaleEffect(layout.scale)
        .offset(y: yOffset)
        // Nearer cards stack in FRONT of farther ones, and both BEHIND the main photo (main is zIndex 20). So a
        // distance-1 card overlaps and hides the distance-2 card's tucked portion — the stacked-behind look.
        .zIndex(Double(10 - distance))
    }

    private func wheelCards() -> [StreamTriageCarousel.Card] {
        StreamTriageCarousel.cards(focusedID: liveID, in: model.visible.map(\.id))
    }

    private func warmWheelNeighbours() {
        for card in wheelCards() {
            model.ensureDecryptedForDisplay(card.id, priority: .utility)
        }
    }

    @ViewBuilder
    private func photoLayer(aperture: CGSize) -> some View {
        let frame = feedFrame(for: liveID, in: aperture)
        if model.decryptedImage(liveID) != nil || model.decryptedVideoURL(liveID) != nil {
            // ONE-UP — a Live Photo gets the same play affordance as a video (`livePrefersMotion`), so its
            // paired movie is playable here (audio on the explicit play), not just a motionless still.
            // AF62 — and it OPENS PLAYING (`autoplays`): the grid you double-tapped from is already looping this
            // clip, so a static one-up would visibly stop it. This is the ONLY site that sets it — `adjacentCard`
            // must not, or the wheel's four sidecars all play at once. The `.id(liveID)` on this layer means a
            // wheel-browse remounts the surface and re-fires the trigger for free.
            StreamProtectedMediaContent(model: model, id: liveID, big: true, livePrefersMotion: true,
                                        autoplays: true)
                .frame(width: frame.width, height: frame.height)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(StreamingTheme.Palette.hairline2, lineWidth: 1))
                .scaleEffect(zoomState.zoom)
                .offset(pan)
                .accessibilityIdentifier("stream-peek-photo")
        } else {
            EncryptedScenePlaceholder(big: true, loading: model.displayDecrypting.contains(liveID), failed: model.displayDecryptDidFail(liveID), retiredWorld: model.displayIsRetiredWorld(liveID), onRetry: { model.retryDisplayDecrypt(liveID) })
                .frame(width: frame.width, height: frame.height)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    /// The provenance info pill — CHROME over the 1-up media (never baked into the image). Shown only when the
    /// peeked media carries a stamp we could read back locally (`model.provenanceStamp`); otherwise gracefully
    /// absent. Top-leading and Island-cleared, clear of the trailing heart / leading hide HUDs (both centred).
    /// Especially meaningful on a RECEIVED video: the parent sees who took it (the "Taken by …" headline).
    @ViewBuilder
    private func provenanceInfoOverlay(aperture: CGSize) -> some View {
        if let stamp = model.provenanceStamp(liveID) {
            ProvenanceInfoPill(
                content: ProvenanceInfoContent(stamp: stamp, clickName: { model.clickName($0) }),
                maxWidth: min(max(0, aperture.width - 24), 340)
            )
            .padding(.leading, 12)
            .padding(.top, provenanceTopInset + 8)
            .accessibilityIdentifier("stream-peek-provenance")
        }
    }

    private func feedFrame(for id: BlobID, in aperture: CGSize) -> CGSize {
        StreamPeekGeometry.feedFrame(imageSize: imageSize(for: id), in: aperture)
    }

    private func imageSize(for id: BlobID) -> CGSize {
        if let img = model.decryptedImage(id) { return img.size }
        if let aspect = model.displayAspect(id), aspect > 0 {
            return CGSize(width: aspect, height: 1)
        }
        return CGSize(width: 1, height: 1)
    }

    private func pinch(aperture: CGSize) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let factor = lastMagnification > 0 ? value / lastMagnification : 1
                lastMagnification = value
                guard !dismissedThisPinch else { return }

                // Secondary exit: pinch-in past feed-scale dismisses to grid.
                if factor < 1.0, zoomState.isSnapped {
                    dismissedThisPinch = true
                    Haptics.navTap()
                    onDismiss()
                    return
                }

                zoomState.applyPinch(factor: factor)
                reclampPan(aperture: aperture)
            }
            .onEnded { _ in
                lastMagnification = 1
                dismissedThisPinch = false
                if zoomState.isSnapped {
                    withAnimation(.easeOut(duration: 0.15)) { snapClean(aperture: aperture) }
                }
            }
    }

    private func drag(aperture: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if zoomState.isZoomed {
                    let raw = CGSize(width: panAtDragStart.width + value.translation.width,
                                     height: panAtDragStart.height + value.translation.height)
                    pan = clampPan(raw, aperture: aperture)
                    return
                }
                // AT FIT — one axis per drag. A predominantly-HORIZONTAL pull is the K2 hide/love swipe toward a
                // side icon; a VERTICAL pull is the browse. Latch the axis once so a diagonal never does both.
                let dx = value.translation.width
                let dy = value.translation.height
                if !horizontalSwipeLatched && !browsedThisDrag {
                    horizontalSwipeLatched = abs(dx) > abs(dy)
                }
                if horizontalSwipeLatched {
                    // K2 — track the swipe live: the photo slides with the finger and the targeted side icon grows.
                    swipeX = dx
                } else if !browsedThisDrag {
                    if case .browse(let dir) = FocusBrowse.action(isSnapped: true, verticalTranslation: dy) {
                        lastBrowse = dir
                        withAnimation(.easeInOut(duration: 0.22)) {
                            if model.peekNeighbour(dir) { browsedThisDrag = true; Haptics.selectionTick() }
                        }
                    }
                }
            }
            .onEnded { _ in
                panAtDragStart = pan
                browsedThisDrag = false
                // K2 — commit the hide/love if the swipe crossed the threshold, else spring the photo back.
                if horizontalSwipeLatched {
                    let committed = abs(swipeX) >= swipeCommitDistance
                    if committed {
                        // AF21 — advance in the direction the user was TRAVELLING, not always toward newer. A pure
                        // love/hide swipe is horizontal and never updates `lastBrowse`, so it faithfully holds the
                        // last VERTICAL browse direction (or the `.older` default on a freshly-opened 1-up):
                        // scrolling down-feed (finger up ⇒ `.older`) then loving/hiding advances to the OLDER
                        // neighbour; scrolling up-feed (finger down ⇒ `.newer`) advances to the NEWER one. So "the
                        // next photo comes from the direction I was going" holds — and rapid triage without a
                        // vertical browse keeps flowing the same way. `lastBrowse` ALSO drives the `slide`
                        // transition, so reading it (and NOT overwriting it) keeps the chosen neighbour and the exit
                        // animation consistent — the card leaves the way the feed was moving.
                        //
                        // Resolve the neighbour BEFORE mutating: a hide removes the current photo from the visible
                        // order (and nils `peekedID`), so `peekNeighbour` afterwards would find nothing and fall
                        // back to a dismiss. Capture the neighbour id from the current order up front, commit the
                        // love/hide, then peek that captured id — so HIDE advances exactly like LOVE.
                        let advanceDir = lastBrowse
                        let order = model.visible.map(\.id)
                        let nextNeighbour = FocusBrowse.neighbour(of: liveID, in: order, direction: advanceDir)
                        if swipeX > 0 {
                            if !model.effectiveHearted(liveID) { model.toggleFavourite(liveID) }  // swipe-RIGHT LOVES
                            Haptics.tap()
                        } else if !model.isPhotoHidden(liveID) {
                            model.hidePhoto(liveID)         // swipe-LEFT toward the eye HIDES
                            Haptics.tap()
                        }
                        // The photo has been dealt with — scroll it away to the travel-direction neighbour. Reset
                        // the slide offset instantly (no spring-back — the card is leaving) so the transition reads
                        // cleanly. `lastBrowse` already equals `advanceDir`, so the `slide` transition matches the
                        // direction we advance: OLDER ⇒ the current card slides UP and the older photo enters from
                        // the BOTTOM; NEWER ⇒ the current card slides DOWN and the newer photo enters from the TOP.
                        swipeX = 0
                        withAnimation(.easeInOut(duration: 0.22)) {
                            if let nextNeighbour {
                                model.peek(nextNeighbour)   // advance to the pre-captured neighbour (love OR hide)
                            } else {
                                onDismiss()                 // genuinely no next photo ⇒ close the 1-up
                            }
                        }
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { swipeX = 0 }
                    }
                }
                horizontalSwipeLatched = false
            }
    }

    private func doubleTap(aperture: CGSize) -> some Gesture {
        TapGesture(count: 2)
            .onEnded {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    zoomState.toggleDoubleTap()
                    if zoomState.isSnapped { snapClean(aperture: aperture) }
                    else { reclampPan(aperture: aperture) }
                }
                Haptics.tap()
            }
    }

    private func clampPan(_ raw: CGSize, aperture: CGSize) -> CGSize {
        let fit = feedFrame(for: liveID, in: aperture)
        return InspectClamp.clampedPan(raw, fitContent: fit, aperture: aperture,
                                       zoom: zoomState.zoom, fitZoom: FocusZoomState.fitZoom)
    }

    private func reclampPan(aperture: CGSize) {
        pan = clampPan(pan, aperture: aperture)
        panAtDragStart = pan
    }

    private func snapClean(aperture: CGSize) {
        zoomState.snapToFit()
        pan = .zero
        panAtDragStart = .zero
    }

    private var slide: AnyTransition {
        switch lastBrowse {
        case .older:
            return .asymmetric(insertion: .move(edge: .bottom), removal: .move(edge: .top))
        case .newer:
            return .asymmetric(insertion: .move(edge: .top), removal: .move(edge: .bottom))
        }
    }
}
